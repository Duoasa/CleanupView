@testable import CleanupKit
import Darwin
import Foundation
import Testing

/// No production cache or real inventory is opened. The payloads deliberately
/// look nothing like an application checkpoint so the store stays opaque.
private final class SnapshotFixture: Sendable {
    let root: URL
    let parent: URL
    let store: SnapshotStore
    var container: URL { URL(fileURLWithPath: store.directory, isDirectory: true) }
    var active: URL { container.appendingPathComponent("current", isDirectory: true) }
    var staged: URL { container.appendingPathComponent("pending", isDirectory: true) }
    let files = ["inventory.sqlite", "space.sqlite"]

    init() throws {
        let temp = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(temp) }
        root = URL(fileURLWithPath: String(cString: temp), isDirectory: true)
            .appendingPathComponent("CV-Store-\(UUID())", isDirectory: true)
        parent = root.appendingPathComponent("Cache", isDirectory: true)
        for dir in [root, parent] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
        store = try #require(SnapshotStore(parent: parent))
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func folder(_ byte: UInt8? = nil) throws -> URL {
        let path = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        if let byte {
            for (index, file) in files.enumerated() {
                let url = path.appendingPathComponent(file)
                try Data([byte, UInt8(index)]).write(to: url, options: .withoutOverwriting)
                try #require(chmod(url.path, 0o600) == 0)
            }
        }
        return path
    }

    func assertFiles(_ directory: URL, byte: UInt8) throws {
        for (index, name) in files.enumerated() {
            let file = directory.appendingPathComponent(name)
            #expect(try Data(contentsOf: file) == Data([byte, UInt8(index)]))
            var st = stat()
            try #require(lstat(file.path, &st) == 0)
            #expect(st.st_mode & 0o7777 == 0o600 && st.st_nlink == 1)
        }
    }

    @discardableResult
    func commit(_ byte: UInt8, replacing old: UInt8? = nil) throws -> URL {
        let scratch = try folder(byte)
        try #require(store.publish(from: scratch, manifest: Data([byte]), replacing: old.map { Data([$0]) }))
        return scratch
    }

    func edit(_ url: URL) throws {
        let fd = open(url.path, O_NOFOLLOW_ANY | O_WRONLY | O_CLOEXEC)
        try #require(fd >= 0)
        defer { close(fd) }
        try #require(pwrite(fd, "X", 1, 0) == 1)
    }
}

@Suite struct SnapshotStoreTests {
    @Test func reopenedStoreClonesBothFilesAndOldReadersKeepTheirView() throws {
        let f = try SnapshotFixture()
        let initial = try f.commit(1)
        let reopened = try #require(SnapshotStore(parent: f.parent))
        let reader = try f.folder()
        #expect(reopened.manifest() == Data([1]))
        try #require(reopened.restore(into: reader, matching: Data([1])))
        try f.edit(initial.appendingPathComponent("inventory.sqlite"))
        try f.assertFiles(reader, byte: 1)
        try f.assertFiles(f.active, byte: 1)
        try f.commit(2, replacing: 1)
        try f.assertFiles(f.active, byte: 2)
        try f.assertFiles(reader, byte: 1)
        let updated = try f.folder()
        try #require(reopened.restore(into: updated, matching: Data([2])))
        try f.edit(updated.appendingPathComponent("space.sqlite"))
        try f.assertFiles(f.active, byte: 2)
        #expect(reopened.clear())
        #expect(reopened.clear())
        #expect(f.store.manifest() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.container.path).isEmpty)
        try f.assertFiles(reader, byte: 1)
    }

    @Test func concurrentWritersCannotPublishAgainstTheSameCheckpoint() async throws {
        let f = try SnapshotFixture()
        try f.commit(1)
        let sources = try (2...8).map { try f.folder(UInt8($0)) }
        let accepted = await withTaskGroup(of: UInt8?.self, returning: [UInt8].self) { writers in
            for (index, url) in sources.enumerated() {
                let code = UInt8(index + 2)
                writers.addTask {
                    guard let store = SnapshotStore(parent: f.parent) else { return nil }
                    return store.publish(from: url, manifest: Data([code]), replacing: Data([1])) ? code : nil
                }
            }
            var winners = [UInt8]()
            for await winner in writers { if let winner { winners.append(winner) } }
            return winners
        }
        try #require(accepted.count == 1)
        #expect(f.store.manifest() == Data(accepted))
        try f.assertFiles(f.active, byte: accepted[0])
        let scratch = try f.folder()
        #expect(!f.store.restore(into: scratch, matching: Data([1])))
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty)
        #expect(!f.store.publish(from: sources[0], manifest: Data([99]), replacing: nil))
    }

    @Test func interruptedStagingAndUncollectedOldGenerationDoNotReplaceTheActivePair() throws {
        for incomplete in [true, false] {
            let f = try SnapshotFixture()
            let old = f.root.appendingPathComponent("Saved", isDirectory: true)
            let fm = FileManager.default
            try f.commit(1)
            try fm.moveItem(at: f.active, to: old)
            try f.commit(2)
            try fm.moveItem(at: f.active, to: f.staged)
            try fm.moveItem(at: old, to: f.active)
            if incomplete {
                try fm.moveItem(at: f.staged.appendingPathComponent("manifest.plist"),
                                to: f.staged.appendingPathComponent("manifest.partial"))
                try fm.removeItem(at: f.staged.appendingPathComponent("space.sqlite"))
            }
            let next = try #require(SnapshotStore(parent: f.parent))
            #expect(next.manifest() == Data([1]))
            let source = try f.folder(3)
            try #require(next.publish(from: source, manifest: Data([3]), replacing: Data([1])))
            try f.assertFiles(f.active, byte: 3)
            #expect(!fm.fileExists(atPath: f.staged.path))
        }
    }

    @Test func incompleteSourcesAndLiveJournalsNeverDisplaceACommittedPair() throws {
        let f = try SnapshotFixture()
        try f.commit(1)
        let dir = try f.folder(2)
        let journal = dir.appendingPathComponent("space.sqlite-wal")
        try Data([1]).write(to: journal)
        #expect(!f.store.publish(from: dir, manifest: Data([2]), replacing: Data([1])))
        try FileManager.default.removeItem(at: journal)
        #expect(!f.store.publish(from: dir, manifest: Data(), replacing: Data([1])))
        let space = dir.appendingPathComponent("space.sqlite")
        try #require(chmod(space.path, 0o644) == 0)
        #expect(!f.store.publish(from: dir, manifest: Data([2]), replacing: Data([1])))
        try FileManager.default.removeItem(at: space)
        #expect(!f.store.publish(from: dir, manifest: Data([2]), replacing: Data([1])))
        #expect(f.store.manifest() == Data([1]))
        try f.assertFiles(f.active, byte: 1)
    }

    @Test func changedFileOrOpaqueCheckpointForcesFreshScan() throws {
        for which in ["inventory.sqlite", "space.sqlite", nil] {
            let f = try SnapshotFixture()
            try f.commit(1)
            let names = try FileManager.default.contentsOfDirectory(atPath: f.active.path)
            let marker = try #require(names.first { $0.hasPrefix(".cleanupview-") })
            try f.edit(f.active.appendingPathComponent(which ?? marker))
            #expect(f.store.manifest() == nil)
            let scratch = try f.folder()
            #expect(!f.store.restore(into: scratch, matching: Data([1])))
            #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty)
            try f.commit(2)
            try f.assertFiles(f.active, byte: 2)
        }
    }

    @Test func linkedOrSubstitutedFilesAreNotTrustedReplacedOrDeleted() throws {
        for replacement in ["symlink", "hardlink", "regular"] {
            let f = try SnapshotFixture()
            try f.commit(1)
            let fm = FileManager.default
            let path = f.active.appendingPathComponent("space.sqlite")
            let other = try f.folder(2)
            let fixture = other.appendingPathComponent("space.sqlite")
            try fm.removeItem(at: path)
            switch replacement {
            case "hardlink": try fm.linkItem(at: fixture, to: path)
            case "symlink": try fm.createSymbolicLink(at: path, withDestinationURL: fixture)
            default: try fm.copyItem(at: fixture, to: path)
            }
            #expect(f.store.manifest() == nil)
            #expect(!f.store.publish(from: try f.folder(3), manifest: Data([3]), replacing: nil))
            let scratch = try f.folder()
            #expect(!f.store.restore(into: scratch, matching: Data([1])))
            #expect(try fm.contentsOfDirectory(atPath: scratch.path).isEmpty)
            #expect(!f.store.clear())
            #expect(try Data(contentsOf: path) == Data([2, 1]))
            #expect(try Data(contentsOf: fixture) == Data([2, 1]))
        }
    }

    @Test func refusingSharedAndRenamedCacheDirectoriesPreservesOriginalData() throws {
        let f = try SnapshotFixture()
        try f.commit(1)
        let fm = FileManager.default
        let surrogate = try f.folder()
        let prior = f.root.appendingPathComponent("Prior", isDirectory: true)
        try fm.moveItem(at: f.container, to: prior)
        try fm.createSymbolicLink(at: f.container, withDestinationURL: prior)
        #expect(SnapshotStore(parent: f.parent) == nil)
        #expect(f.store.manifest() == nil)
        try fm.removeItem(at: f.container)
        try fm.moveItem(at: surrogate, to: f.container)
        #expect(!f.store.publish(from: try f.folder(2), manifest: Data([2]), replacing: nil))
        #expect(!f.store.clear())
        #expect(try fm.contentsOfDirectory(atPath: f.container.path).isEmpty)
        try f.assertFiles(prior.appendingPathComponent("current"), byte: 1)
        try #require(chmod(f.container.path, 0o755) == 0)
        #expect(SnapshotStore(parent: f.parent) == nil)
    }

    @Test func nonemptyTargetsAndUnexpectedCacheChildrenStayUntouched() throws {
        let f = try SnapshotFixture()
        try f.commit(1)
        let target = try f.folder()
        let unrelated = target.appendingPathComponent("space.sqlite")
        try Data([42]).write(to: unrelated)
        #expect(!f.store.restore(into: target, matching: Data([1])))
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path) == ["space.sqlite"])
        #expect(try Data(contentsOf: unrelated) == Data([42]))
        let unexpected = f.active.appendingPathComponent("unknown")
        try Data([99]).write(to: unexpected)
        #expect(f.store.manifest() == nil)
        #expect(!f.store.clear())
        #expect(try Data(contentsOf: unexpected) == Data([99]))
    }
}
