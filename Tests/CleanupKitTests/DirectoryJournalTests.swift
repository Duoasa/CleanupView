@testable import CleanupKit
import CoreServices
import Darwin
import Foundation
import Testing

private final class JournalFixture {
    let base: URL
    let root: URL
    let scratch: URL

    init() throws {
        let temp = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(temp) }
        base = URL(fileURLWithPath: String(cString: temp), isDirectory: true)
            .appendingPathComponent("CV-Journal-\(UUID())", isDirectory: true)
        root = base.appendingPathComponent("Disk", isDirectory: true)
        scratch = base.appendingPathComponent("CleanupView-\(UUID())", isDirectory: true)
        for path in [base, root, scratch] {
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    func capture() throws -> DirectoryCheckpoint {
        try #require(DirectoryJournal.capture(root: root.path, scratch: scratch.path))
    }

    func replay(_ since: DirectoryCheckpoint) throws -> (checkpoint: DirectoryCheckpoint, changes: [DirectoryChange]) {
        try #require(DirectoryJournal.replay(since: since, root: root.path, excluding: [scratch.path]))
    }
}

@Suite(.serialized) struct DirectoryJournalTests {
    private func shallow(_ path: String) -> DirectoryChange { .init(path: path, recursive: false) }
    private func subtree(_ path: String) -> DirectoryChange { .init(path: path, recursive: true) }
    private let file = UInt32(kFSEventStreamEventFlagItemIsFile)
    private let directory = UInt32(kFSEventStreamEventFlagItemIsDir)
    private let created = UInt32(kFSEventStreamEventFlagItemCreated)
    private let removed = UInt32(kFSEventStreamEventFlagItemRemoved)
    private let renamed = UInt32(kFSEventStreamEventFlagItemRenamed)

    @Test func preciseFileHintsYieldToBroadEventsAndStayBounded() {
        var events = DirectoryEvents(root: "/", excluding: [])
        events.consume(path: "/A/one", flags: file | created, id: 20)
        events.consume(path: "/A/two", flags: file | renamed, id: 21)
        events.consume(path: "/A/one", flags: file | removed, id: 22)
        #expect(events.changes(includeFiles: true)?.first?.files == ["one", "two"])
        events.consume(path: "/A", flags: directory, id: 23)
        events.consume(path: "/A/three", flags: file, id: 24)
        events.consume(path: "/B/link", flags: UInt32(kFSEventStreamEventFlagItemIsSymlink), id: 25)
        events.consume(path: "/B/new", flags: file, id: 26)
        for i in 0..<2050 {
            events.consume(path: "/C/\(i)", flags: file, id: UInt64(27 + i))
        }
        #expect(events.changes(includeFiles: true) == [shallow("/A"), shallow("/B"), shallow("/C")])
    }

    @Test func changedFilesUseOnlyTheirImmediateParents() {
        var events = DirectoryEvents(root: "/", excluding: ["/private/cache"])
        for path in ["Users/Tester/Documents/one", "/Users/Tester/Documents/two",
                     "/System/Volumes/Data/Users/Tester/Documents/大文件.txt", "/private/cache/ignored"] {
            events.consume(path: path, flags: file | created, id: 21)
        }
        events.consume(path: "/System/Volumes/Data/.extra/hard", flags: UInt32(kFSEventStreamEventFlagItemIsHardlink), id: 22)
        events.consume(path: "/private/cache-extra/link", flags: UInt32(kFSEventStreamEventFlagItemIsSymlink), id: 23)
        #expect(events.result == [shallow("/.extra"), shallow("/Users/Tester/Documents"), shallow("/private/cache-extra")])
    }

    @Test func structuralChangesTrackBothParentsAndReplacedSubtrees() {
        var events = DirectoryEvents(root: "/Fixture", excluding: [])
        events.consume(path: "/Fixture/Old/Was", flags: directory | renamed | removed, id: 20)
        events.consume(path: "/Fixture/New/Now", flags: directory | renamed | created, id: 21)
        events.consume(path: "/Fixture/New/Now/Nested/file", flags: file, id: 22)
        events.consume(path: "/Fixture/New/Now-near/Nested/file", flags: file, id: 23)
        events.consume(path: "/Fixture-other/file", flags: file, id: 24)
        #expect(events.result == [shallow("/Fixture/New"), shallow("/Fixture/New/Now-near/Nested"),
                                  subtree("/Fixture/New/Now"), shallow("/Fixture/Old"), subtree("/Fixture/Old/Was")])
    }

    @Test func permissionChangesAndCoalescedDirectoriesUpgradeToRecursive() {
        var events = DirectoryEvents(root: "/Fixture", excluding: [])
        events.consume(path: "/Fixture/Folder/", flags: directory, id: 1)
        events.consume(path: "/Fixture/Folder/Deep/file", flags: file, id: 2)
        events.consume(path: "/Fixture/Folder", flags: directory | UInt32(kFSEventStreamEventFlagItemChangeOwner), id: 3)
        events.consume(path: "/Fixture/Shared", flags: directory | UInt32(kFSEventStreamEventFlagMustScanSubDirs), id: 4)
        #expect(events.result == [shallow("/Fixture"), subtree("/Fixture/Folder"), subtree("/Fixture/Shared")])
    }

    @Test func logLossResetMountAndUnauditablePathsRejectReuse() {
        for flag in [kFSEventStreamEventFlagUserDropped, kFSEventStreamEventFlagKernelDropped,
                     kFSEventStreamEventFlagEventIdsWrapped, kFSEventStreamEventFlagRootChanged,
                     kFSEventStreamEventFlagMount, kFSEventStreamEventFlagUnmount] {
            var events = DirectoryEvents(root: "/", excluding: ["/ignored"])
            events.consume(path: "/ignored", flags: UInt32(flag), id: 12)
            events.consume(path: nil, flags: UInt32(kFSEventStreamEventFlagHistoryDone), id: 13)
            #expect(events.result == nil)
        }
        for bad in ["/Users/../private", "/Users/.", "/private//tmp", "/private//", "/Users/\0", nil] {
            var events = DirectoryEvents(root: "/", excluding: [])
            events.consume(path: bad, flags: file, id: 1)
            #expect(events.result == nil)
        }
        for id in [0, UInt64.max] {
            var events = DirectoryEvents(root: "/", excluding: [])
            events.consume(path: "/System", flags: file, id: id)
            #expect(events.result == nil)
        }
    }

    @Test func ordinaryPrivacyJournalTrafficIsNotAnAuthorizationChange() {
        let tcc = "/Users/Tester/Library/Application Support/com.apple.TCC"
        var events = DirectoryEvents(root: "/", excluding: [])
        events.consume(path: tcc + "/TCC.db-journal", flags: file | created | removed, id: 22)
        events.consume(path: "/Library/Logs/com.apple.TCC/ordinary.log", flags: file, id: 23)
        #expect(events.result == [shallow("/Library/Logs/com.apple.TCC"), shallow(tcc)])
        for path in [tcc + "/TCC.db", "/Library/Application Support/com.apple.TCC/TCC.db-wal"] {
            var changed = events
            changed.consume(path: path, flags: file, id: 24)
            #expect(changed.result == nil)
        }
        events.consume(path: tcc, flags: directory | renamed, id: 25)
        #expect(events.result == nil)
    }

    @Test func previousScratchRemovalDoesNotRecurseThroughTemporaryRoot() {
        let now = "/private/tmp/CleanupView-\(UUID())"
        let old = "/private/tmp/CleanupView-\(UUID())"
        var events = DirectoryEvents(root: "/", excluding: [now, "/private/cache"])
        events.consume(path: now + "/inventory.sqlite", flags: file, id: 22)
        events.consume(path: "/private/cache/snapshot/summary", flags: file, id: 23)
        #expect(events.result?.isEmpty == true)
        events.consume(path: old, flags: directory | removed, id: 24)
        events.consume(path: old + "/inventory.sqlite", flags: file | removed, id: 25)
        events.consume(path: "/private/tmp/CleanupView-Project", flags: directory | created, id: 26)
        #expect(events.result == [shallow("/private/tmp"), subtree("/private/tmp/CleanupView-Project")])
    }

    @Test func actualDeviceReplayCatchesImmediateRepeatedEditsWithoutSleeping() throws {
        let f = try JournalFixture()
        let parent = f.root.appendingPathComponent("中文 Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        let file = parent.appendingPathComponent("change")
        var checkpoint = try f.capture()
        // Exercise the same Codable boundary as a different app process.
        for i in 0..<5 {
            try Data("edit-\(i)".utf8).write(to: file)
            let persisted = try JSONDecoder().decode(DirectoryCheckpoint.self, from: JSONEncoder().encode(checkpoint))
            let replay = try f.replay(persisted)
            #expect(replay.changes == [shallow(parent.path)])
            #expect(replay.checkpoint != checkpoint)
            checkpoint = replay.checkpoint
        }
        try FileManager.default.removeItem(at: file)
        let replay = try f.replay(checkpoint)
        #expect(replay.changes == [shallow(parent.path)])
        #expect(try f.replay(replay.checkpoint).changes.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.scratch.path).isEmpty)
    }

    @Test func actualDeviceRenameAndChildAdditionReachBothSides() throws {
        let f = try JournalFixture()
        let source = f.root.appendingPathComponent("Source", isDirectory: true)
        let target = f.root.appendingPathComponent("Target", isDirectory: true)
        for dir in [source, target] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        }
        let before = source.appendingPathComponent("old")
        let after = target.appendingPathComponent("new")
        try Data([1, 2, 3]).write(to: before)
        let checkpoint = try f.capture()
        try FileManager.default.moveItem(at: before, to: after)
        let added = source.appendingPathComponent("added", isDirectory: true)
        try FileManager.default.createDirectory(at: added, withIntermediateDirectories: false)
        let result = try f.replay(checkpoint)
        #expect(result.changes.contains(shallow(source.path)))
        #expect(result.changes.contains(shallow(target.path)))
        #expect(result.changes.contains(subtree(added.path)))
    }

    @Test func replacedOrRestrictedRootCannotReuseItsOldCheckpoint() throws {
        let f = try JournalFixture()
        let prior = try f.capture()
        try #require(chmod(f.root.path, 0o500) == 0)
        defer { _ = chmod(f.root.path, 0o700) }
        #expect(DirectoryJournal.changes(since: prior, root: f.root.path, excluding: [f.scratch.path]) == nil)
        try #require(chmod(f.root.path, 0o700) == 0)
        try FileManager.default.moveItem(at: f.root, to: f.base.appendingPathComponent("Old"))
        try FileManager.default.createDirectory(at: f.root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        #expect(DirectoryJournal.replay(since: prior, root: f.root.path, excluding: [f.scratch.path]) == nil)
    }

    @Test func fallbackTemporaryDirectoryAndChangedIdentity() throws {
        let f = try JournalFixture()
        let prior = try #require(DirectoryJournal.capture(root: f.root.path))
        try Data([9]).write(to: f.root.appendingPathComponent("file"))
        #expect(DirectoryJournal.changes(since: prior, root: f.root.path, excluding: [f.scratch.path]) == [shallow(f.root.path)])

        let data = try JSONEncoder().encode(prior)
        var checkpoint = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let scope = try #require(checkpoint["scope"] as? [String: Any])
        for key in ["journal", "bundle"] {
            var changed = scope
            changed[key] = UUID().uuidString
            checkpoint["scope"] = changed
            let updated = try JSONSerialization.data(withJSONObject: checkpoint)
            let stale = try JSONDecoder().decode(DirectoryCheckpoint.self, from: updated)
            #expect(DirectoryJournal.changes(since: stale, root: f.root.path, excluding: []) == nil)
        }
    }

    @Test func markerRefusesSymlinkAndUnprotectedDirectories() throws {
        let f = try JournalFixture()
        let link = f.base.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f.scratch)
        #expect(DirectoryJournal.capture(root: f.root.path, scratch: link.path) == nil)
        try #require(chmod(f.scratch.path, 0o755) == 0)
        #expect(DirectoryJournal.capture(root: f.root.path, scratch: f.scratch.path) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.scratch.path).isEmpty)
    }
}
