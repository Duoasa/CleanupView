@testable import CleanupKit
import Darwin
import Foundation
import Testing

/// Every file operation, including the simulated Trash, stays under a unique
/// temporary home. These tests never call FileManager.trashItem.
private final class RecoveryFixture {
    let root: URL
    let home: URL
    let history: URL
    let trash: URL
    private let fs = FileManager.default

    init() throws {
        let temp = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(temp) }
        root = URL(fileURLWithPath: String(cString: temp), isDirectory: true)
            .appendingPathComponent("CleanupView-\(UUID())", isDirectory: true)
        home = root.appendingPathComponent("Home", isDirectory: true)
        history = root.appendingPathComponent("Journal", isDirectory: true)
        trash = root.appendingPathComponent("Bin", isDirectory: true)
        try fs.createDirectory(at: home, withIntermediateDirectories: true)
        try fs.createDirectory(at: trash, withIntermediateDirectories: false)
    }

    deinit { try? fs.removeItem(at: root) }

    func store(_ alternate: (@Sendable (URL) throws -> URL?)? = nil) -> RecoveryStore {
        let bin = trash
        return RecoveryStore(history: history, home: home, trashDirectory: bin, trash: alternate ?? { source in
            let destination = bin.appendingPathComponent(UUID().uuidString + "-" + source.lastPathComponent)
            try FileManager.default.moveItem(at: source, to: destination)
            return destination
        })
    }

    func file(_ path: String, bytes: Int = 4096) throws -> MoveCandidate {
        let url = home.appendingPathComponent(path, isDirectory: false)
        try fs.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url, options: [.withoutOverwriting])
        return try snapshot(url)
    }

    func snapshot(_ url: URL, kind: MoveCandidate.Kind = .file) throws -> MoveCandidate {
        var s = stat()
        try #require(lstat(url.path, &s) == 0)
        return MoveCandidate(url: url, device: UInt64(UInt32(bitPattern: s.st_dev)), inode: s.st_ino,
                             changedSeconds: Int64(s.st_ctimespec.tv_sec), changedNanos: Int64(s.st_ctimespec.tv_nsec),
                             allocatedBytes: s.st_blocks * 512, kind: kind)
    }

    func exists(_ item: MoveCandidate) -> Bool { fs.fileExists(atPath: item.url.path) }
    func binItems() throws -> [URL] { try fs.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil) }
}

@Suite("Recovery", .serialized) struct RecoveryTests {
    @Test func persistedReceiptsRestoreIndividuallyAndAsBatch() async throws {
        let sample = try RecoveryFixture()
        let items = try [sample.file("A/文件 %\n.txt"), sample.file("B/文件 %\n.txt")]
        let store = sample.store()
        #expect(try await store.history().isEmpty)
        let summary = try await store.move(items, title: "分析", protectedPaths: [])
        #expect(summary.moved == 2)
        #expect(summary.bytes == items.reduce(0) { $0 + $1.allocatedBytes })
        #expect(try sample.binItems().count == 2)
        #expect(items.allSatisfy { !sample.exists($0) })

        let reopened = sample.store()
        let batches = try await reopened.history()
        let first = try #require(batches.first)
        #expect(first.moved == 2)
        #expect(first.title == "分析")
        let entries = try await reopened.entries(in: first.id)
        #expect(entries.map(\.original) == items.map(\.url))
        #expect(try await reopened.restore(first.id, itemID: entries[1].id).moved == 1)
        #expect(sample.exists(items[1]))
        #expect(!sample.exists(items[0]))
        #expect(try await reopened.restore(first.id).moved == 1)
        #expect(items.allSatisfy(sample.exists))
        #expect(try await reopened.history().first?.restored == 2)
        #expect(try sample.binItems().isEmpty)
    }

    @Test func noOverwriteAndParentReplacementAreRetryable() async throws {
        let sample = try RecoveryFixture()
        let item = try sample.file("Documents/report.txt")
        let store = sample.store()
        #expect(try await store.move([item], title: "分析", protectedPaths: []).moved == 1)
        let batches = try await store.history()
        let id = try #require(batches.first?.id)
        let replacement = try sample.file("Documents/report.txt", bytes: 1)
        #expect(try await store.restore(id).skipped == 1)
        #expect(try Data(contentsOf: replacement.url).count == 1)

        let folder = item.url.deletingLastPathComponent()
        let moved = sample.home.appendingPathComponent("Elsewhere")
        try FileManager.default.moveItem(at: folder, to: moved)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        #expect(try await store.restore(id).skipped == 1)
        #expect(!sample.exists(item))
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.moveItem(at: moved, to: folder)
        try FileManager.default.removeItem(at: replacement.url)
        #expect(try await store.restore(id).moved == 1)
        #expect(try Data(contentsOf: item.url).count == 4096)
    }

    @Test func staleOrBusyFilesAreSkipped() async throws {
        let sample = try RecoveryFixture()
        let a = try sample.file("Downloads/app.dmg")
        let b = try sample.file("Photos/abc.jpg")
        let c = try sample.file("Library/Caches/demo.dat")
        try Data([1, 2, 3]).write(to: a.url)
        try FileManager.default.linkItem(at: b.url, to: sample.home.appendingPathComponent("alias"))
        let linked = try sample.snapshot(b.url)
        let handle = try FileHandle(forReadingFrom: c.url)
        defer { try? handle.close() }
        let store = sample.store()
        let result = try await store.move([a, linked, c], title: "清理", protectedPaths: [])
        #expect(result.skipped == 3)
        let batches = try await store.history()
        let id = try #require(batches.first?.id)
        let notes = try await store.entries(in: id).map(\.note)
        #expect(notes == [RecoveryIssue.changed, .protected, .busy].map(\.localizedDescription))
        #expect(try sample.binItems().isEmpty)
    }

    @Test func pathAndSensitiveFileProtection() async throws {
        let sample = try RecoveryFixture()
        let denied = [
            "Out/.git/index", ".ssh/secret", "Downloads/test.crdownload", "Demo.app/Contents/Info.plist",
            "Library/Mobile Documents/test", "Library/CloudStorage/demo", ".codex/sessions/thread.jsonl",
            ".codex/worktrees/source.txt", "Documents/secret.pem", ".Trash/file", "Project/backup/note",
            "Library/Caches/Service Worker/CacheStorage/log", "Photos.photoslibrary/original",
            "Library/Preferences/preferences.plist", "Work/Locked/File", "Topic/Readme.md"
        ]
        let items = try denied.map { try sample.file($0) }
        let pins = [sample.home.path + "/work/LOCKED", sample.home.path + "/TOPIC/readme.md"]
        let result = try await sample.store().move(items, title: "保护", protectedPaths: pins)
        #expect(result.skipped == items.count)
        #expect(items.allSatisfy(sample.exists))
        #expect(try sample.binItems().isEmpty)

        let policy = try RecoveryPolicy(home: sample.home, history: sample.history, trash: sample.trash, protected: [])
        for path in [
            "Library/Caches/com.demo/a", "Library/Logs/demo.log", "Library/Application Support/Demo/Code Cache/blob",
            "Library/Application Support/Google/Chrome/Default/Cache/Data/entry",
            "Library/Application Support/Microsoft Edge/Default/GPUCache/data_0",
            "Library/Developer/Xcode/DerivedData/App/Build/Intermediates.noindex/file", ".npm/_cacache/cache",
            ".cache/file", ".codex/cache/a", ".claude/cache/a", ".gemini/antigravity/cache/a",
            ".cargo/registry/cache/demo.crate", ".gradle/caches/a", "Downloads/setup.pkg"
        ] {
            try policy.checkPath(sample.home.appendingPathComponent(path), kind: .file)
        }
    }

    @Test func bulkOccupancyAndPaging() async throws {
        let sample = try RecoveryFixture()
        let items = try (0..<257).map { try sample.file("Library/Caches/\($0).bin", bytes: $0 + 1) }
        let handle = try FileHandle(forReadingFrom: items[149].url)
        defer { try? handle.close() }
        let store = sample.store()
        let result = try await store.move(items, title: "批量", protectedPaths: [])
        #expect(result.moved == 256)
        #expect(result.skipped == 1)
        #expect(sample.exists(items[149]))
        let batches = try await store.history()
        let batch = try #require(batches.first)
        #expect(batch.total == 257)
        #expect(try await store.entries(in: batch.id, limit: 300).count == 200)
        let slice = try await store.entries(in: batch.id, offset: 149, limit: 2)
        #expect(slice.map(\.status) == [.skipped, .moved])
        #expect(slice.first?.note == RecoveryIssue.busy.localizedDescription)
        #expect(try await store.restore(batch.id).moved == 256)
        #expect(items.allSatisfy(sample.exists))
    }

    @Test func missingOrReplacedReceiptsAreNeverReplayed() async throws {
        let sample = try RecoveryFixture()
        let item = try sample.file("Pictures/a.jpg")
        let store = sample.store()
        #expect(try await store.move([item], title: "清理", protectedPaths: []).moved == 1)
        let batches = try await store.history()
        let id = try #require(batches.first?.id)
        let original = try #require(try sample.binItems().first)
        try FileManager.default.removeItem(at: original)
        try Data([2]).write(to: original)
        #expect(try await store.restore(id).uncertain == 1)
        #expect(try await store.restore(id).moved == 0)
        #expect(!sample.exists(item))
        #expect(try Data(contentsOf: original) == Data([2]))

        let other = try sample.file("Pictures/b.jpg")
        let fake = sample.store { _ in nil }
        #expect(try await fake.move([other], title: "模拟中断", protectedPaths: []).uncertain == 1)
        #expect(sample.exists(other))
        #expect(try await store.history().count == 2)
    }

    @Test func journalProtectionAndAmbiguousIntent() async throws {
        let sample = try RecoveryFixture()
        let item = try sample.file("file.txt")
        let store = sample.store()
        do {
            let db = try RecoveryJournal(folder: sample.history)
            _ = try db.plan([item][...], batch: UUID(), title: "中断")
            _ = withExtendedLifetime(db) {
                #expect(throws: RecoveryIssue.inUse) { try RecoveryJournal(folder: sample.history) }
            }
        }
        let batches = try await store.history()
        let batch = try #require(batches.first)
        #expect(batch.uncertain == 1)
        #expect(try await store.restore(batch.id).moved == 0)
        #expect(sample.exists(item))

        let other = try RecoveryFixture()
        try FileManager.default.createSymbolicLink(at: other.history, withDestinationURL: sample.history)
        await #expect(throws: RecoveryIssue.journal) {
            try await other.store().move([try other.file("blocked")], title: "无权限", protectedPaths: [])
        }
        #expect(try other.binItems().isEmpty)
    }

    @Test func cancellationPreservesCompletedReceiptsAndResumesOneBatch() async throws {
        let sample = try RecoveryFixture()
        let items = try (0..<70).map { try sample.file("Data/\($0).tmp", bytes: 1) }
        let store = sample.store()
        let id = UUID()
        let work = Task {
            try await store.move(items, title: "文件分析", protectedPaths: [], batchID: id) { completed in
                if completed == 3 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        let interrupted = try await work.value
        #expect(interrupted.cancelled)
        #expect(interrupted.moved == 3)
        #expect(try sample.binItems().count == 3)
        #expect(items.dropFirst(3).allSatisfy(sample.exists))
        let page = try sample.file("Data/another.tmp")
        let next = try await store.move([page], title: "文件分析", protectedPaths: [], batchID: id)
        #expect(next.moved == 1)
        let batches = try await store.history()
        #expect(batches.count == 1)
        #expect(batches.first?.moved == 4)
        #expect(try await store.restore(id).moved == 4)
        #expect(items.allSatisfy(sample.exists))
        #expect(sample.exists(page))
    }

    @Test func symlinkSwapAndOutsideDestinationsAreRefused() async throws {
        let sample = try RecoveryFixture()
        let item = try sample.file("A/Original.md")
        let real = item.url.deletingLastPathComponent()
        let replacement = sample.home.appendingPathComponent("Relocated")
        try FileManager.default.moveItem(at: real, to: replacement)
        try FileManager.default.createSymbolicLink(at: real, withDestinationURL: replacement)
        #expect(try await sample.store().move([item], title: "分析", protectedPaths: []).skipped == 1)
        #expect(sample.exists(item))
        #expect(try sample.binItems().isEmpty)

        let falseDestination = try sample.file("B/Note.txt")
        let elsewhere = sample.home.appendingPathComponent("Elsewhere")
        let redirected = sample.store { source in
            try FileManager.default.moveItem(at: source, to: elsewhere)
            return elsewhere
        }
        #expect(try await redirected.move([falseDestination], title: "分析", protectedPaths: []).uncertain == 1)
        let batches = try await redirected.history()
        let latest = try #require(batches.first?.id)
        #expect(try await redirected.restore(latest).moved == 0)
        #expect(FileManager.default.fileExists(atPath: elsewhere.path))
    }

    @Test func validatedAppCacheStillRespectsOpenChildrenAndPins() async throws {
        let sample = try RecoveryFixture()
        let child = try sample.file("Library/Caches/org.demo.test/chunk.cache")
        let item = try sample.snapshot(child.url.deletingLastPathComponent(), kind: .appCache)
        let store = sample.store()
        let withoutValidator = try await store.move([item], title: "卸载", protectedPaths: [])
        #expect(withoutValidator.skipped == 1)
        let pinned = try await store.move([item], title: "卸载", protectedPaths: [child.url.path], validate: { _ in })
        #expect(pinned.skipped == 1)
        let handle = try FileHandle(forReadingFrom: child.url)
        let active = try await store.move([item], title: "卸载", protectedPaths: [], validate: { _ in })
        try handle.close()
        #expect(active.skipped == 1)
        #expect(sample.exists(child))
        let inactive = try await store.move([item], title: "卸载", protectedPaths: [], validate: { _ in })
        #expect(inactive.moved == 1)
        #expect(!sample.exists(child))
        let batches = try await store.history()
        let id = try #require(batches.first?.id)
        #expect(try await store.restore(id).moved == 1)
        #expect(sample.exists(child))
    }

    @Test func failedMoverDistinguishesPreservedAndAmbiguousCases() async throws {
        let sample = try RecoveryFixture()
        let original = try sample.file("Docs/kept")
        let moved = try sample.file("Docs/moved")
        let destination = sample.trash.appendingPathComponent("simulated")
        let store = sample.store { source in
            if source == moved.url { try FileManager.default.moveItem(at: source, to: destination) }
            throw CocoaError(.fileWriteNoPermission)
        }
        let result = try await store.move([original, moved], title: "清理", protectedPaths: [])
        #expect(result.skipped == 1)
        #expect(result.uncertain == 1)
        #expect(result.moved == 0)
        #expect(sample.exists(original))
        #expect(!sample.exists(moved))
    }
}
