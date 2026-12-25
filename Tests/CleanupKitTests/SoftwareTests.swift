@testable import CleanupKit
import Darwin
import Foundation
import Testing
import os

private final class SoftwareSandbox: Sendable {
    let home: URL
    let store: RecoveryStore
    let library: SoftwareLibrary
    let running = OSAllocatedUnfairLock(initialState: SoftwareContext.Running())
    let registered = OSAllocatedUnfairLock(initialState: [URL]())
    let busy = OSAllocatedUnfairLock(initialState: false)

    init() throws {
        let fm = FileManager.default
        let path = try #require(realpath(fm.temporaryDirectory.path, nil))
        defer { free(path) }
        let home = URL(fileURLWithPath: String(cString: path), isDirectory: true)
            .appendingPathComponent("SoftwareTests-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        self.home = home
        let trash = home.appendingPathComponent(".Trash", isDirectory: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: false)
        library = SoftwareLibrary(context: SoftwareContext(
            installations: [home.appendingPathComponent("Applications", isDirectory: true)],
            discarded: trash, library: home.appendingPathComponent("Library", isDirectory: true),
            systemLibrary: home.appendingPathComponent("SystemLibrary", isDirectory: true),
            lastOpened: { url in url.lastPathComponent == "River.app" ? Date(timeIntervalSince1970: 0) : nil },
            running: { [running] in running.withLock { $0 } },
            knownCopies: { [registered] _ in registered.withLock { $0 } },
            busy: { [busy] _ in busy.withLock { $0 } }
        ))
        store = RecoveryStore(history: home.appendingPathComponent("History", isDirectory: true),
                              home: home, trashDirectory: trash) { source in
            guard source.path.hasPrefix(home.path + "/"), !source.path.hasPrefix(trash.path + "/") else {
                throw SoftwareError.unreadable
            }
            let destination = trash.appendingPathComponent(UUID().uuidString + "-" + source.lastPathComponent, isDirectory: source.hasDirectoryPath)
            try FileManager.default.moveItem(at: source, to: destination)
            return destination
        }
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    @discardableResult func write(_ path: String, content: Data = Data([1, 2, 3])) throws -> URL {
        let file = home.appendingPathComponent(path, isDirectory: false)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: file, options: .withoutOverwriting)
        return file
    }

    @discardableResult func app(_ path: String = "Applications/River.app", id: String = "dev.river.app",
                                privileged: Bool = false) throws -> URL {
        var info: [String: Any] = [
            "CFBundleIdentifier": id, "CFBundlePackageType": "APPL",
            "CFBundleExecutable": "River", "CFBundleShortVersionString": "2.0"
        ]
        if privileged { info["SMPrivilegedExecutables"] = ["dev.service": "Example"] }
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
        try write(path + "/Contents/Info.plist", content: data)
        let binary = try write(path + "/Contents/MacOS/River")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        return home.appendingPathComponent(path, isDirectory: true)
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: home.appendingPathComponent(path).path)
    }

    func measured() async throws -> SoftwareApp {
        let apps = try await library.list(.installed).apps
        let app = try #require(apps.first)
        return try await library.measure(app)
    }
}

@Suite struct SoftwareTests {
    @Test func inventoryArrivesBeforeSizesAndLimitsDepth() async throws {
        let s = try SoftwareSandbox()
        let url = try s.app("Applications/套件/River ％🌿.app")
        try s.app("Applications/套件/内部/Hidden.app", id: "dev.hidden")
        try s.app("Applications/套件/River ％🌿.app/Contents/Helper.app", id: "dev.helper")
        try FileManager.default.createSymbolicLink(at: s.home.appendingPathComponent("Applications/Alias.app"),
                                                   withDestinationURL: url)
        let result = try await s.library.list(.installed)
        #expect(result.apps.count == 1)
        let first = try #require(result.apps.first)
        #expect(first.version == "2.0" && first.url == url)
        #expect(first.allocatedBytes == nil && first.removalIssue != nil)
        let checked = try await s.library.measure(first)
        #expect((checked.allocatedBytes ?? 0) > 0)
        #expect(!checked.isPartial && checked.removalIssue == nil)
        _ = try await s.library.list(.installed)
        await #expect(throws: SoftwareError.self) { try await s.library.measure(checked) }
    }

    @Test func blockedBundlesIdentifiersAndIndirectReferences() async throws {
        let s = try SoftwareSandbox()
        try s.app("Applications/Apple.app", id: "com.apple.Example")
        try s.app("Applications/CleanupView.app")
        try s.app("Applications/Helper.app", id: "com.cleanupview.Test")
        try s.app("Applications/Service.app", id: "com.service", privileged: true)
        try s.app("Applications/Invalid.app", id: "../../private/path")
        try s.app("Applications/Shared.app", id: "group.shared.river")
        try s.write("Applications/Broken.app/Contents/Info.plist")
        let apps = try await s.library.list(.installed).apps
        #expect(apps.count == 7)
        for item in apps {
            let result = try await s.library.measure(item)
            #expect(result.removalIssue != nil)
            await #expect(throws: SoftwareError.self) {
                try await s.library.remove([result], data: [], via: s.store, protectedPaths: [])
            }
        }
        #expect(try await s.store.history().isEmpty)
    }

    @Test func associationRequiresExactIdentityAndProtectsPersonalRecords() async throws {
        let s = try SoftwareSandbox()
        try s.app()
        try s.write("Library/Caches/dev.river.app/Cache/f_001122")
        try s.write("Library/Caches/dev.river.app.beta/file.cache")
        try s.write("Library/Caches/River/file.cache")
        try s.write("Library/Logs/dev.river.app/old.log")
        try s.write("Library/Logs/dev.river.app/draft.txt")
        try s.write("Library/Preferences/dev.river.app.plist")
        try s.write("Library/Application Support/dev.river.app/profiles/data.cache")
        try s.write("Library/Group Containers/group.dev.river.app/secret")
        let app = try await s.measured()
        let relations = try await s.library.related(to: app)
        #expect(relations.items.map(\.kind) == [.cache, .logs, .settings, .support])
        #expect(relations.items.filter { $0.restriction == nil }.map(\.kind) == [.cache])
        let protected = relations.items.filter { $0.restriction != nil }
        await #expect(throws: SoftwareError.self) {
            try await s.library.remove([], data: protected, via: s.store, protectedPaths: [])
        }
        let approved = try #require(relations.items.first)
        let result = try await s.library.remove([], data: [approved], via: s.store, protectedPaths: [])
        #expect(result.moved == 1)
        #expect(!s.exists("Library/Caches/dev.river.app"))
        #expect(s.exists("Applications/River.app") && s.exists("Library/Logs/dev.river.app/old.log"))
        #expect(s.exists("Library/Caches/dev.river.app.beta/file.cache"))
        #expect(s.exists("Library/Group Containers/group.dev.river.app/secret"))
    }

    @Test func noDataRemovalWithLinksOfflineContentOrAdditionalCopies() async throws {
        let s = try SoftwareSandbox()
        try s.app()
        let target = try s.write("Library/Caches/dev.river.app/Service Worker/data.cache")
        try s.write("Library/Logs/dev.river.app/entry.log")
        try FileManager.default.createSymbolicLink(at: s.home.appendingPathComponent("Library/Logs/dev.river.app/out"),
                                                   withDestinationURL: target)
        let app = try await s.measured()
        let rows = try await s.library.related(to: app)
        #expect(rows.items.count == 2 && rows.items.allSatisfy { $0.restriction != nil })
        s.registered.withLock { $0 = [s.home.appendingPathComponent("Other.app")] }
        #expect(try await s.library.related(to: app).note != nil)
        s.registered.withLock { $0 = [] }
        try s.app("Applications/Folder/Other.app")
        #expect(try await s.library.related(to: app).note != nil)
    }

    @Test func supplementaryChecksAreOptInAndAlwaysReadOnly() async throws {
        let s = try SoftwareSandbox()
        try s.app()
        try s.write("Library/Containers/dev.river.app/Documents/private")
        try s.write("Library/Group Containers/group.dev.river.app/secret")
        try s.write("SystemLibrary/LaunchDaemons/dev.river.app.plist")
        try s.write("SystemLibrary/PrivilegedHelperTools/dev.river.app")
        let app = try await s.measured()
        #expect(app.isUnused && app.removalIssue != nil)
        #expect(try await s.library.related(to: app).items.isEmpty)
        let extra = try await s.library.additionalLocations(for: app)
        #expect(extra.items.map(\.kind) == [.container, .sharedContainer, .daemon, .helper])
        #expect(extra.items.allSatisfy { $0.restriction != nil })
        await #expect(throws: SoftwareError.self) {
            try await s.library.remove([], data: extra.items, via: s.store, protectedPaths: [])
        }
        #expect(try await s.store.history().isEmpty)
    }

    @Test func rechecksPrivilegedCompanionsAndSystemMarkersBeforeRemoval() async throws {
        let s = try SoftwareSandbox()
        try s.app()
        let item = try await s.measured()
        #expect(item.removalIssue == nil)
        try s.write("SystemLibrary/LaunchDaemons/dev.river.app.plist")
        #expect(try await s.library.remove([item], data: [], via: s.store, protectedPaths: []).skipped == 1)
        #expect(s.exists("Applications/River.app"))
        let other = try s.app("Applications/Other.app", id: "dev.second")
        try s.write("Applications/Other.app/Contents/Library/SystemExtensions/Service")
        let scan = try await s.library.list(.installed)
        #expect(scan.apps.first(where: { $0.url == other })?.restriction != nil)
    }

    @Test func inactiveTrashEvidenceNeverSelectsTrashedBundle() async throws {
        let s = try SoftwareSandbox()
        try s.app(".Trash/River.app")
        try s.write("Library/Logs/dev.river.app/old.log")
        let found = try await s.library.list(.discarded)
        let item = try #require(found.apps.first)
        #expect(item.removalIssue != nil)
        await #expect(throws: SoftwareError.self) {
            try await s.library.remove([item], data: [], via: s.store, protectedPaths: [])
        }
        let data = try await s.library.related(to: item).items
        #expect(data.count == 1 && data[0].restriction == nil)
        try s.app()
        let result = try await s.library.remove([], data: data, via: s.store, protectedPaths: [])
        #expect(result.skipped == 1)
        #expect(s.exists(".Trash/River.app") && s.exists("Library/Logs/dev.river.app"))
    }

    @Test func rechecksRunningStateFileEditsAndGlobalPins() async throws {
        let s = try SoftwareSandbox()
        let app = try s.app()
        let config = try s.write("Applications/River.app/Contents/Resources/local")
        let cache = try s.write("Library/Caches/dev.river.app/file.cache")
        let item = try await s.measured()
        let attached = try await s.library.related(to: item).items
        s.running.withLock { $0 = [(nil, app.path + "/Contents/Helpers/Updates.app")] }
        let active = try await s.library.remove([item], data: attached, via: s.store, protectedPaths: [])
        #expect(active.skipped == 2 && active.moved == 0)
        s.running.withLock { $0 = [] }
        s.busy.withLock { $0 = true }
        let busy = try await s.library.remove([item], data: [], via: s.store, protectedPaths: [])
        #expect(busy.skipped == 1)
        s.busy.withLock { $0 = false }
        let blocked = try await s.library.remove([item], data: attached, via: s.store, protectedPaths: [config.path, cache.path])
        #expect(blocked.skipped == 2)
        try Data(repeating: 42, count: 3).write(to: config)
        try Data(repeating: 42, count: 3).write(to: cache)
        let changed = try await s.library.remove([item], data: attached, via: s.store, protectedPaths: [])
        #expect(changed.skipped == 2 && changed.moved == 0)
        #expect(s.exists("Applications/River.app") && s.exists("Library/Caches/dev.river.app"))
    }

    @Test func explicitDataCanMoveWithPackageAndBeRestoredSeparately() async throws {
        let s = try SoftwareSandbox()
        try s.app()
        try s.write("Library/Caches/dev.river.app/opaque.cache")
        try s.write("Library/Logs/dev.river.app/trace.log.1")
        try s.write("Library/Caches/dev.river.app.cache")
        try s.write("Library/Logs/dev.river.app.log")
        try s.write("Library/Logs/dev.river.application.log")
        let app = try await s.measured()
        let selected = try await s.library.related(to: app).items
        #expect(selected.map(\.kind) == [.cache, .logs, .cacheFile, .logFile])
        let result = try await s.library.remove([app], data: selected, via: s.store, protectedPaths: [])
        #expect(result.moved == 5 && result.skipped == 0)
        #expect(!s.exists("Library/Logs/dev.river.app.log"))
        #expect(!s.exists("Applications/River.app") && s.exists("Library/Logs/dev.river.application.log"))
        let history = try await s.store.history()
        let batch = try #require(history.first)
        let entries = try await s.store.entries(in: batch.id)
        let log = try #require(entries.first { $0.original.lastPathComponent == "dev.river.app.log" })
        #expect(try await s.store.restore(batch.id, itemID: log.id).moved == 1)
        #expect(s.exists("Library/Logs/dev.river.app.log"))
        #expect(!s.exists("Applications/River.app"))
        #expect(try await s.store.restore(batch.id).moved == 4)
        #expect(s.exists("Applications/River.app") && s.exists("Library/Logs/dev.river.app/trace.log.1"))
    }

    @Test func protectsHardLinksExtraBundleFilesAndChangedPackageTargets() async throws {
        let s = try SoftwareSandbox()
        let app = try s.app()
        let cache = try s.write("Library/Caches/dev.river.app.cache")
        try FileManager.default.linkItem(at: cache, to: s.home.appendingPathComponent("Shared"))
        let latest = try await s.measured()
        let rows = try await s.library.related(to: latest).items
        #expect(rows.count == 1 && rows[0].restriction != nil)
        let archived = s.home.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.moveItem(at: app, to: archived)
        try FileManager.default.createSymbolicLink(at: app, withDestinationURL: archived)
        let result = try await s.library.remove([latest], data: [], via: s.store, protectedPaths: [])
        #expect(result.moved == 0 && result.skipped == 1)
        #expect(s.exists("Outside/Contents/MacOS/River"))
        try s.app("Applications/Other.app", id: "dev.river.other")
        try s.write("Applications/Other.app/draft.sketch")
        let other = try await s.measured()
        #expect(other.removalIssue != nil && !other.isUnused)
    }

    @Test func rejectsUnverifiedMixedAndRepeatedSelections() async throws {
        let s = try SoftwareSandbox()
        try s.app()
        try s.app("Applications/Other.app", id: "dev.river.other")
        try s.write("Library/Caches/dev.river.app.cache")
        let listing = try await s.library.list(.installed)
        let river = try #require(listing.apps.first { $0.name == "River" })
        let other = try #require(listing.apps.first { $0.name == "Other" })
        let measured = try await s.library.measure(other)
        let rows = try await s.library.related(to: river).items
        await #expect(throws: SoftwareError.self) {
            try await s.library.remove([river], data: [], via: s.store, protectedPaths: [])
        }
        await #expect(throws: SoftwareError.self) {
            try await s.library.remove([measured, measured], data: [], via: s.store, protectedPaths: [])
        }
        await #expect(throws: SoftwareError.self) {
            try await s.library.remove([measured], data: rows, via: s.store, protectedPaths: [])
        }
        #expect(try await s.store.history().isEmpty)
    }

    @Test func batchUninstallAndRecoveryPreserveUnselectedData() async throws {
        let s = try SoftwareSandbox()
        try s.app()
        try s.app("Applications/Suite/Other.app", id: "dev.other")
        let extra = try s.write("Library/Caches/dev.river.app/file.cache")
        let listing = try await s.library.list(.installed)
        var apps = [SoftwareApp]()
        for item in listing.apps { apps.append(try await s.library.measure(item)) }
        let result = try await s.library.remove(apps, data: [], via: s.store, protectedPaths: [])
        #expect(result.moved == 2 && result.skipped == 0)
        #expect(!s.exists("Applications/River.app") && !s.exists("Applications/Suite/Other.app"))
        #expect(FileManager.default.fileExists(atPath: extra.path))
        let history = try await s.store.history()
        let batch = try #require(history.first)
        let restored = try await s.store.restore(batch.id)
        #expect(restored.moved == 2)
        #expect(s.exists("Applications/River.app") && s.exists("Applications/Suite/Other.app"))
    }
}
