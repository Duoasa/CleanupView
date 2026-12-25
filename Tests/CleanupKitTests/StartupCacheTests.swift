@testable import CleanupKit
import CoreServices
import Darwin
import Foundation
import Testing
import os

/// Simulate the device event log. All on-disk mutations are confined to a
/// fresh private fixture. No user directory, permission or OS log is changed.
private final class PreviewFixture: Sendable {
    let base: URL
    let disk: URL
    let parent: URL
    let samples = [
        StartupSummary(path: "/Applications", allocated: 2_048, files: 3, partial: false),
        StartupSummary(path: "/Users", allocated: 4_096, files: 4, partial: true),
        StartupSummary(path: "/System", allocated: 5_120, files: 5, partial: false)
    ]
    var container: URL { parent.appendingPathComponent("org.cleanupview.Startup", isDirectory: true) }
    var file: URL { container.appendingPathComponent("summary-v1.json") }

    struct State: Sendable {
        var current: UInt64 = 42
        var journal: String? = "fixture"
        var now = Date(timeIntervalSince1970: 1_700_000_000)
        var changes: Set<String>? = []
        var checkpoints = [UInt64]()
    }
    let state = OSAllocatedUnfairLock(initialState: State())

    init() throws {
        let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(resolved) }
        base = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            .appendingPathComponent("CV-History-\(UUID())", isDirectory: true)
        parent = base.appendingPathComponent("Storage", isDirectory: true)
        disk = base.appendingPathComponent("Disk", isDirectory: true)
        for dir in [base, parent, disk] + samples.map({ disk.appendingPathComponent($0.path, isDirectory: true) }) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    func cache(duringReplay: @escaping @Sendable () -> Void = {}) -> StartupCache {
        let events = StartupEvents(
            identity: { [state] _ in state.withLock { $0.journal } },
            current: { [state] _, _ in state.withLock { $0.current } },
            changes: { [state] query in
                duringReplay()
                return state.withLock {
                    $0.checkpoints.append(query.since)
                    return $0.changes
                }
            }
        )
        return StartupCache(root: disk, cacheRoot: parent, events: events, now: { [state] in state.withLock { $0.now } })
    }

    func save(_ extras: [StartupSummary] = []) async {
        let instance = cache()
        await instance.begin()
        await instance.store(samples + extras)
    }
}

@Suite struct StartupCacheTests {
    @Test func cacheStoresOnlyKnownAggregateNamesAndReopensWithoutSelections() async throws {
        let f = try PreviewFixture()
        await f.cache().store(f.samples)
        #expect(!FileManager.default.fileExists(atPath: f.file.path))
        let privateNames = ["/Users/Person/documents/movie.mov", "/Users/Person", "/Volumes/External",
                            "/System/Volumes/Data", "/Users/../Applications", "/unlisted", "/"]
        await f.save(privateNames.map { StartupSummary(path: $0, allocated: 300, files: 1, partial: false) }
                        + f.samples)
        let data = try Data(contentsOf: f.file)
        #expect(data.count < 16 * 1024)
        let contents = String(decoding: data, as: UTF8.self)
        #expect(!contents.contains("Person") && !contents.contains("External") && !contents.contains(f.base.lastPathComponent))
        #expect(!contents.contains("selected") && !contents.contains("picked"))
        var stamp = stat()
        try #require(lstat(f.file.path, &stamp) == 0)
        #expect(stamp.st_mode & 0o077 == 0 && stamp.st_nlink == 1)
        try #require(lstat(f.container.path, &stamp) == 0)
        #expect(stamp.st_mode & 0o077 == 0)
        #expect(await f.cache().load() == f.samples)
        await f.cache().clear()
        #expect(await f.cache().load().isEmpty)
    }

    @Test func changesDuringAndAfterTraversalInvalidateOnlyThoseBranches() async throws {
        let f = try PreviewFixture()
        let first = f.cache()
        await first.begin()
        f.state.withLock { $0.current = 55; $0.changes = ["/Users"] }
        await first.store(f.samples)
        f.state.withLock { $0.current = 60; $0.changes = ["/System"] }
        let other = f.cache()
        await other.begin()
        #expect(await other.load() == [f.samples[0]])
        #expect(f.state.withLock { $0.checkpoints } == [42, 55])
    }

    @Test func staleFutureMissingHistoryAndResetJournalsAreRejected() async throws {
        let f = try PreviewFixture()
        let changes: [@Sendable (inout PreviewFixture.State) -> Void] = [
            { $0.now.addTimeInterval(6 * 60 * 60) }, { $0.now.addTimeInterval(-1) },
            { $0.current = 20 }, { $0.current = 0 }, { $0.journal = nil },
            { $0.journal = "replacement" }, { $0.changes = nil }
        ]
        for change in changes {
            f.state.withLock { $0 = .init() }
            await f.save()
            #expect(await f.cache().load() == f.samples)
            f.state.withLock { change(&$0) }
            #expect(await f.cache().load().isEmpty)
            f.state.withLock { $0 = .init() }
            #expect(await f.cache().load().isEmpty)
        }
    }

    @Test func changedFolderPermissionsAndReplacedRootsCannotReuseSizes() async throws {
        let f = try PreviewFixture()
        await f.save()
        let users = f.disk.appendingPathComponent("Users", isDirectory: true)
        try #require(chmod(users.path, 0o500) == 0)
        defer { _ = chmod(users.path, 0o700) }
        #expect(await f.cache().load() == [f.samples[0], f.samples[2]])
        try #require(chmod(users.path, 0o700) == 0)
        try FileManager.default.moveItem(at: f.disk, to: f.base.appendingPathComponent("Previous"))
        try FileManager.default.createDirectory(at: f.disk, withIntermediateDirectories: false)
        #expect(await f.cache().load().isEmpty)
    }

    @Test func permissionChangeDuringReplayHidesThatBranchImmediately() async throws {
        let f = try PreviewFixture()
        await f.save()
        let users = f.disk.appendingPathComponent("Users").path
        defer { _ = chmod(users, 0o700) }
        let reader = f.cache { _ = chmod(users, 0o500) }
        #expect(await reader.load() == [f.samples[0], f.samples[2]])
    }

    @Test func resetDuringReplayOrFailureToCheckpointDiscardsOldHints() async throws {
        let f = try PreviewFixture()
        await f.save()
        let broken = f.cache { f.state.withLock { $0.journal = "recreated" } }
        #expect(await broken.load().isEmpty)
        f.state.withLock { $0 = .init() }
        #expect(await f.cache().load().isEmpty)
        await f.save()
        let stale = f.cache()
        await stale.begin()
        f.state.withLock { $0.changes = nil }
        await stale.store(f.samples)
        f.state.withLock { $0 = .init() }
        #expect(await f.cache().load().isEmpty)
    }

    @Test func aConcurrentCommitSurvivesFailedLoadAndOlderSave() async throws {
        let f = try PreviewFixture()
        let other = f.cache()
        await other.begin()
        await other.store([f.samples[2]])
        let newer = try Data(contentsOf: f.file)
        for loading in [true, false] {
            await f.save()
            let slow = f.cache {
                // A different launch finishes writing during the event replay.
                try? newer.write(to: f.file)
            }
            if loading {
                f.state.withLock { $0.changes = nil }
                #expect(await slow.load().isEmpty)
                f.state.withLock { $0.changes = [] }
            } else {
                await slow.begin()
                await slow.store([f.samples[1]])
            }
            #expect(await f.cache().load() == [f.samples[2]])
        }
    }

    @Test func differentUserOrMountIdentityInvalidatesPreview() async throws {
        let f = try PreviewFixture()
        for userChanged in [true, false] {
            await f.save()
            let data = try Data(contentsOf: f.file)
            var snapshot = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            var scope = try #require(snapshot["scope"] as? [String: Any])
            if userChanged {
                scope["user"] = geteuid() ^ 1
            } else {
                var data = try #require(scope["data"] as? [String: Any])
                let volume = try #require(data["volume"] as? Int32)
                data["volume"] = volume ^ 1
                scope["data"] = data
            }
            snapshot["scope"] = scope
            try JSONSerialization.data(withJSONObject: snapshot).write(to: f.file)
            #expect(await f.cache().load().isEmpty)
            #expect(!FileManager.default.fileExists(atPath: f.file.path))
        }
    }

    @Test func linkedAndUntrustedPreviewFilesAreNotFollowedOrOverwritten() async throws {
        let f = try PreviewFixture()
        let fm = FileManager.default
        let target = f.base.appendingPathComponent("Other")
        let bytes = Data("external fixture".utf8)
        try bytes.write(to: target)
        try fm.createDirectory(at: f.container, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.createSymbolicLink(at: f.file, withDestinationURL: target)
        await f.save()
        #expect(await f.cache().load().isEmpty)
        await f.cache().clear()
        #expect(try fm.destinationOfSymbolicLink(atPath: f.file.path) == target.path)
        try fm.removeItem(at: f.file)
        try #require(chmod(target.path, 0o600) == 0)
        try fm.linkItem(at: target, to: f.file)
        await f.save()
        await f.cache().clear()
        #expect(try Data(contentsOf: f.file) == bytes)
        #expect(try Data(contentsOf: target) == bytes)
    }

    @Test func invalidPayloadsAndExcessiveTotalsCannotReachTheUI() async throws {
        let f = try PreviewFixture()
        await f.save()
        for payload in [Data([0, 1]), Data(repeating: 97, count: 20_000)] {
            try payload.write(to: f.file)
            try #require(chmod(f.file.path, 0o600) == 0)
            #expect(await f.cache().load().isEmpty)
        }
        let cache = f.cache()
        await cache.begin()
        await cache.store([
            .init(path: "/Users", allocated: Int64.max, files: 0, partial: true),
            .init(path: "/Applications", allocated: 100, files: -1, partial: false),
            .init(path: "/System", allocated: -100, files: 1, partial: true)
        ])
        #expect(await f.cache().load().isEmpty)
    }

    @Test func droppedRootResetAndVolumeEventsFailClosed() {
        let query = StartupEvents.Query(device: 1, since: 40, root: "/", excluded: "/private/cache", saving: false)
        for flag in [kFSEventStreamEventFlagUserDropped, kFSEventStreamEventFlagKernelDropped,
                     kFSEventStreamEventFlagEventIdsWrapped, kFSEventStreamEventFlagRootChanged,
                     kFSEventStreamEventFlagMount, kFSEventStreamEventFlagUnmount] {
            var history = StartupChanges(query)
            "/Users".withCString { history.consume(path: $0, flags: UInt32(flag), id: 42) }
            history.consume(path: nil, flags: UInt32(kFSEventStreamEventFlagHistoryDone), id: 42)
            #expect(history.changedBranches == nil)
        }
        for path in ["", "/", "/System/Volumes/Data", "/Library/Application Support/com.apple.TCC/"] {
            var history = StartupChanges(query)
            path.withCString { history.consume(path: $0, flags: 0, id: 42) }
            history.consume(path: nil, flags: UInt32(kFSEventStreamEventFlagHistoryDone), id: 42)
            #expect(history.changedBranches == nil)
        }
    }

    @Test func historyRequiresSentinelAndMatchesWholePathComponents() {
        let query = StartupEvents.Query(device: 1, since: 40, root: "/", excluded: "/private/cache", saving: false)
        var history = StartupChanges(query)
        for path in ["Users/Fixture", "/Users2", "/Library2", "private/cache/", "/private/cache/summary",
                     "/System/Volumes/Data/Applications/Editor.app/", "/OPT/homebrew"] {
            path.withCString { history.consume(path: $0, flags: 0, id: 42) }
        }
        #expect(history.changedBranches == nil)
        history.consume(path: nil, flags: UInt32(kFSEventStreamEventFlagHistoryDone), id: 42)
        #expect(history.changedBranches == ["/Users", "/Applications", "/opt"])
        "/private/cache-extra".withCString {
            history.consume(path: $0, flags: UInt32(kFSEventStreamEventFlagMustScanSubDirs), id: 43)
        }
        #expect(history.changedBranches?.contains("/private") == true)
    }
}
