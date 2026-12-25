// Compiled separately by scripts/smoke.sh. Its only scan roots live in this run's fixture directory.
import AppKit
@testable import CleanupKit
import SwiftUI

@MainActor @main final class SmokePreview {
    let workspace: Workspace
    init() {
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .appendingPathComponent("Sample", isDirectory: true)
        let library = SoftwareLibrary(context: SoftwareContext(
            installations: [home.appending(path: "Applications",directoryHint: .isDirectory)],
            discarded: home.appending(path: ".Trash",directoryHint: .isDirectory),
            library: home.appending(path: "Library",directoryHint: .isDirectory),
            systemLibrary: home.appending(path: "Shared",directoryHint: .isDirectory),
            lastOpened: { _ in nil }, running: { [] }, knownCopies: { _ in [] }, busy: { _ in false }))
        let startup = home.deletingLastPathComponent().appendingPathComponent("Startup", isDirectory: true)
        let disk = StartupDisk(root: startup, home: startup.appendingPathComponent("Users/Tester", isDirectory: true))
        let bin = home.deletingLastPathComponent().appendingPathComponent("TestBin", isDirectory: true)
        let journal = home.deletingLastPathComponent().appendingPathComponent("TestJournal", isDirectory: true)
        let recovery = RecoveryStore(history: journal, home: home, trashDirectory: bin) { file in
            guard file.path.hasPrefix(home.path + "/") else { throw Failure.selection }
            let destination = bin.appendingPathComponent(file.lastPathComponent)
            try FileManager.default.moveItem(at: file, to: destination)
            return destination
        }
        workspace = Workspace(software: SoftwareModel(library: library), disk: disk, smartHome: home,
                              recovery: recovery)
    }
    var host: NSWindow!
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let preview = SmokePreview()
        preview.host = NSWindow(contentRect: NSRect(x: -8100, y: -8100, width: 1010, height: 660),
                                styleMask: [.titled,.closable,.resizable], backing: .buffered, defer: false)
        preview.host.contentView = NSHostingView(rootView: WorkspaceView().environment(preview.workspace))
        preview.host.orderBack(nil)
        Task { @MainActor in
            do {
                try await preview.run()
                print("UI smoke passed")
                exit(0)
            } catch {
                print("UI smoke failed", error)
                exit(1)
            }
        }
        app.run()
    }
    enum Failure: Error { case snapshot, scan, selection, timeout }

    private var output: URL { URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true) }

    func capture(_ name: String) async throws {
        try await Task.sleep(for: .milliseconds(320))
        guard let view = host.contentView
        else { throw Failure.snapshot }
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure.snapshot }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw Failure.snapshot }
        try data.write(to: output.appendingPathComponent(name + ".png"))
    }

    private func waitForPage(_ model: ReviewModel) async throws {
        let end = ContinuousClock.now + .seconds(20)
        while model.scanning || model.loading || model.editing {
            if ContinuousClock.now > end { throw Failure.timeout }
            try await Task.sleep(for: .milliseconds(30))
        }
        guard model.failure == nil, model.index != nil else { throw Failure.scan }
    }

    // Replay this fixture's real worker IDs without racing its short scan.
    private func verifyLiveNavigation(_ frame: StartupFrame, root: IndexedItem, users: IndexedItem,
                                      tester: IndexedItem, index: FileIndex) async throws {
        // Reuse a real directory ID in an older snapshot. It must never be
        // eligible for navigation, live totals or the new scan's file list.
        let previous = StartupEntry(id: users.id, name: users.name, bytes: 123_000_000, files: 100,
                                    folder: true, partial: true, finished: true, blocked: false)
        let past = StartupFrame(id: frame.id, path: frame.path, items: [previous], more: false,
                                largest: frame.largest, finished: true, historical: true)
        let session = StartupSession(root: root.url.path)
        session.receive(past)
        session.enter(users.id)
        guard session.showingPrevious, session.previous == past, session.here.id == 1,
              session.frame == nil, session.largest.isEmpty, !session.here.finished else { throw Failure.scan }
        guard frame.id == 1, frame.path == root.url.path, frame.finished, !frame.blocked, frame.largest.count == 1,
              frame.largest.first?.path == tester.url.path + "/Downloads/Example.mov" else { throw Failure.scan }
        let locked = StartupEntry(id: .max, name: "Locked", bytes: 0, files: 0, folder: true,
                                  partial: true, finished: true, blocked: true)
        let file = StartupEntry(id: -1, name: "本目录文件", bytes: 8192, files: 2, folder: false,
                                partial: false, finished: true, blocked: false)
        let pending = StartupEntry(id: users.id, name: users.name, bytes: users.allocated, files: users.count,
                                   folder: true, partial: false, finished: false, blocked: false)
        let rows = frame.items.map { $0.id == users.id ? pending : $0 }
        let preview = StartupFrame(id: frame.id, path: frame.path, items: rows + [locked, file],
                                   more: false, largest: frame.largest)
        session.receive(preview)
        session.receive(past)
        guard !session.showingPrevious, session.frame == preview else { throw Failure.scan }
        session.enter(locked.id)
        session.enter(file.id)
        session.enter(999)
        guard session.here.id == 1 else { throw Failure.scan }

        let content = host.contentView
        defer { host.contentView = content }
        host.contentView = NSHostingView(rootView: ScanInfo(model: workspace.files)
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .windowBackgroundColor)))
        try await capture("startup-details")
        host.contentView = NSHostingView(rootView: StartupProgress(model: workspace.files, session: session)
            .environment(workspace).background(Color(nsColor: .windowBackgroundColor)))
        try await capture("live-directory")
        session.showPrevious(true)
        session.enter(users.id)
        guard session.showingPrevious, session.here.id == 1 else { throw Failure.scan }
        try await capture("live-previous")
        session.showPrevious(false)
        session.enter(users.id)
        session.receive(preview)
        session.receive(StartupFrame(id: users.id, path: root.url.path, items: [], more: false, largest: []))
        guard session.here.id == users.id, session.frame == nil, session.largest == frame.largest
        else { throw Failure.scan }
        let child = StartupEntry(id: tester.id, name: tester.name, bytes: tester.allocated, files: tester.count,
                                 folder: true, partial: false, finished: false, blocked: false)
        session.receive(StartupFrame(id: users.id, path: users.url.path, items: [child],
                                     more: false, largest: frame.largest))
        session.enter(tester.id)
        guard session.trail.count == 3, session.here.path == tester.url.path else { throw Failure.scan }
        session.receive(StartupFrame(id: tester.id, path: tester.url.path, items: [],
                                     more: false, largest: frame.largest, finished: true))
        guard session.here.finished, !session.here.partial, !session.here.blocked else { throw Failure.scan }
        session.back(to: 1)
        guard session.frame == preview else { throw Failure.scan }
        session.enter(users.id)
        session.enter(tester.id)
        session.select(.largest)
        try await capture("live-largest")
        session.select(.directory)
        let result = try await session.destination(in: index, root: root)
        session.back()
        guard result.trail.map(\.id) == [root.id, users.id, tester.id], result.query.folder?.id == tester.id,
              result.query.mode == .folder, session.sealed, session.here.id == tester.id else { throw Failure.scan }

        let denied = StartupSession(root: root.url.path)
        denied.receive(preview)
        denied.enter(users.id)
        denied.receive(StartupFrame(id: users.id, path: users.url.path, items: [], more: false,
                                    largest: [], finished: true, partial: true, blocked: true))
        guard denied.here.finished, denied.here.partial, denied.here.blocked else { throw Failure.scan }
        denied.back()
        guard denied.here.id == root.id else { throw Failure.scan }
        denied.enter(users.id)
        let fallback = try await denied.destination(in: index, root: root)
        guard fallback.trail == [root], fallback.query.folder == root else { throw Failure.scan }

        let space = StartupSession(root: root.url.path)
        space.receive(past)
        space.receive(preview)
        space.enter(users.id)
        space.restartFull()
        guard space.here.id == 1, space.frame == nil, space.previous == nil, space.largest.isEmpty
        else { throw Failure.scan }
        space.receive(preview)
        space.enter(users.id)
        space.finishSpaceOnly(frame)
        space.receive(past)
        space.enter(users.id)
        guard space.spaceOnly, space.here.id == 1, space.frame == frame, space.here.finished,
              space.largest == frame.largest, !space.hasPrevious else { throw Failure.scan }
        host.contentView = NSHostingView(rootView: StartupProgress(model: workspace.files, session: space)
            .environment(workspace).background(Color(nsColor: .windowBackgroundColor)))
        try await capture("live-space-only")
    }

    private func verifyDiskSurface(_ index: FileIndex) async throws {
        let profile = try await index.diskProfile()
        let capacity = profile.bytes * 2
        let free = capacity / 3
        let map = DiskSurface(capacity: capacity, available: free, profile: profile)
        let firstPass = ScanTrail(elapsed: 0.02 * ScanTrail.period, repeating: false)
        let secondPass = ScanTrail(elapsed: 1.02 * ScanTrail.period, repeating: true)
        let finished = ScanTrail(elapsed: ScanTrail.duration, repeating: false)
        guard firstPass.color(at: 0.99) == nil, firstPass.color(at: 0.01) != nil,
              secondPass.color(at: 0.99) != nil, secondPass.color(at: 0.01) != nil,
              secondPass.color(at: 0.03) == nil else { throw Failure.snapshot }
        var expected = Dictionary(uniqueKeysWithValues: profile.groups.map {
            (DiskSurface.Kind.files($0.category), $0.bytes)
        })
        expected[.available] = free
        expected[.unclassified] = capacity - free - profile.bytes
        for (i, sector) in map.sectors.enumerated() {
            let rect = sector.rect
            for cell in sector.pixels {
                guard let rgb = cell.color.components, rgb.count >= 3,
                      rgb[0] == rgb[1], rgb[1] == rgb[2],
                      finished.color(at: cell.position) == nil else { throw Failure.snapshot }
            }
            let r = sqrt(62 * 62 + rect.midY * (200 * 200 - 62 * 62))
            let point = CGPoint(x: 200 + r * sin(sector.angle), y: 200 - r * cos(sector.angle))
            guard expected.removeValue(forKey: sector.kind) == sector.bytes, !sector.pixels.isEmpty,
                  (sector.kind == .available ? rect.height == 1 : rect.height < 1),
                  rect.width < 1, map.hit(point, size: 400) == i,
                  abs(rect.width * rect.height - Double(sector.bytes) / Double(capacity)) < 1e-12
            else { throw Failure.snapshot }
        }
        guard expected.isEmpty, map.hit(CGPoint(x: 200, y: 200), size: 400) == nil,
              map.hit(.zero, size: 400) == nil,
              let users = profile.groups.first(where: { $0.category == .users }),
              users.bands.count == 2 else { throw Failure.snapshot }
        var heat = FileHeat(bands: users.bands)
        let small = heat.consume(bytes: Double(users.bands[0].bytes) / 2)
        let mixed = heat.consume(bytes: Double(users.bands[0].bytes))
        let large = heat.consume(bytes: 1)
        guard small < mixed, mixed < large, abs(mixed - (small + large) / 2) < 1e-12 else {
            throw Failure.snapshot
        }
        // An overfull snapshot cannot authorize fabricated category sizes.
        let stale = DiskSurface(capacity: capacity, available: capacity - 1, profile: profile)
        guard Set(stale.sectors.map(\.kind)) == [.used, .available] else { throw Failure.snapshot }

        // The same free-space sector must span every track, with or without an index.
        for (surface, fraction) in [(map, Double(free) / Double(capacity)), (stale, Double(capacity - 1) / Double(capacity)),
                                    (DiskSurface(capacity: 100, available: 72, profile: nil), 0.72),
                                    (DiskSurface(capacity: 100, available: 100, profile: nil), 1.0)] {
            let available = surface.sectors.filter { $0.kind == .available }
            guard available.count == 1, let wedge = available.first,
                  wedge.rect == CGRect(x: 0, y: 0, width: fraction, height: 1) else { throw Failure.snapshot }
            for radius in [62.1, 100.0, 150.0, 199.9] {
                let point = CGPoint(x: 200 + radius * sin(wedge.angle), y: 200 - radius * cos(wedge.angle))
                guard let i = surface.hit(point, size: 400), surface.sectors[i].kind == .available
                else { throw Failure.snapshot }
            }
        }
        let full = DiskSurface(capacity: capacity, available: 0, profile: profile)
        guard !full.sectors.contains(where: { $0.kind == .available }) else { throw Failure.snapshot }
    }

    private func verifyStartupDisk() async throws {
        let startup = output.appendingPathComponent("Startup", isDirectory: true)
        for (path, size) in [("Users/Tester/Downloads/Example.mov", 10_020_000),
                             ("Users/Tester/Documents/Report.pdf", 450_000),
                             ("Applications/Sample.app/Contents/sample", 3_400_000),
                             ("Library/Support/Library.bin", 1_445_000),
                             ("System/Applications/System.app/Contents/main", 980_000),
                             ("private/tmp/tempfile", 88_000), ("opt/homebrew/bin/tool", 86_000),
                             ("Volumes/External/outside", 4096), ("System/Volumes/Data/Users/alias", 4096),
                             ("System/Volumes/Data/.extra/other", 18_000)] {
            let file = startup.appendingPathComponent(path, isDirectory: false)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 65, count: size).write(to: file, options: .withoutOverwriting)
        }
        let model = workspace.files
        guard !model.hasStarted, model.index == nil, !model.scanning else { throw Failure.scan }
        workspace.selectModule(.files)
        guard model.scanning, model.wholeMac, !model.canEdit, let live = model.startup else { throw Failure.scan }
        guard !workspace.canClearIndex else { throw Failure.scan }
        model.select([1], true)
        model.review()
        guard !model.reviewing, !model.editing, model.total == .empty, model.index == nil else { throw Failure.selection }
        try await waitForPage(model)
        guard let index = model.index, model.total.count == 0, model.showMap, model.hasMap,
              model.pulse?.totals.files == 8, model.rows.items.count == 7,
              let space = model.spaceElapsed, let total = model.scanElapsed, space <= total,
              model.pulse?.incremental == false, model.pulse?.refreshed == model.pulse?.directories,
              model.startup == nil, live.sealed, let root = model.trail.first, let frame = live.frame,
              let users = model.rows.items.first, users.name == "Users" else { throw Failure.scan }
        try await verifyDiskSurface(index)
        try await capture("whole-mac")
        model.openFolder(users)
        try await waitForPage(model)
        guard model.trail.count == 2, let tester = model.rows.items.first, tester.name == "Tester" else { throw Failure.scan }
        try await verifyLiveNavigation(frame, root: root, users: users, tester: tester, index: index)
        model.back()
        try await waitForPage(model)
        guard model.trail.count == 1 && model.returnTarget == users.id else { throw Failure.scan }
        model.change { $0.mode = .largest; $0.minimumBytes = 10_000_000 }
        try await waitForPage(model)
        guard model.rows.items.map(\.name) == ["Example.mov"] else { throw Failure.scan }
        try await capture("largest")
        workspace.selectModule(.smart)
        workspace.selectModule(.files)
        guard !model.scanning, model.index === index else { throw Failure.scan }
        workspace.analyzeMac(forceFull: true)
        model.startup?.select(.largest)
        try await waitForPage(model)
        guard model.query.mode == .largest, model.query.minimumBytes == 10_000_000, model.trail.count == 1,
              model.rows.items.map(\.name) == ["Example.mov"], model.startup == nil else { throw Failure.scan }
        // Only exercise the UI state transition. Never clear a user's real index.
        guard workspace.canClearIndex, workspace.beginOperation() else { throw Failure.scan }
        var cleared = false
        await workspace.clearStartupIndex { cleared = true; return true }
        guard !cleared, model.index != nil else { throw Failure.scan }
        workspace.endOperation()
        await workspace.clearStartupIndex { false }
        guard workspace.clearIndexFailed, model.index != nil else { throw Failure.scan }
        workspace.clearIndexFailed = false
        await workspace.clearStartupIndex {
            cleared = workspace.busy && !workspace.canClearIndex
            return true
        }
        guard cleared, !workspace.busy, model.index == nil, model.pulse == nil,
              model.spaceElapsed == nil, model.scanElapsed == nil,
              model.rows.items.isEmpty, model.total == .empty else { throw Failure.scan }
        workspace.analyzeMac()
        guard let stopped = model.startup else { throw Failure.scan }
        model.stop()
        stopped.receive(frame)
        guard stopped.sealed, stopped.frame == nil, model.startup == nil else { throw Failure.scan }
        workspace.selectModule(.smart)
        workspace.selectModule(.files)
        guard model.hasStarted, !model.scanning, model.index == nil else { throw Failure.scan }
        try await capture("stopped")
    }

    private func verifySmartNavigation() async throws {
        let model = workspace.smart
        // One partially selected category, several manual choices, and a read-only group.
        func sample(_ name: String, _ bytes: Int) throws {
            let file = workspace.smartHome.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 65, count: bytes).write(to: file, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)],
                                                  ofItemAtPath: file.path)
        }
        try sample("Library/Caches/Example/preview.bin", 820_000)
        try sample(".codex/sessions/example.jsonl", 180_000)
        try sample(".npm/_cacache/sample.dat", 320_000)
        workspace.startCurrent()
        guard model.smartPage == .scanning, !model.canEdit else { throw Failure.scan }
        try await waitForPage(model)
        guard model.smartPage == .results, let first = model.index, model.total.count == 2,
              let cache = model.groups.first(where: { $0.id == "cache" }),
              cache.eligibleFiles == 2, cache.selectedFiles == 1,
              let locked = model.groups.first(where: { $0.id == "sessions" }),
              locked.eligibleFiles == 0 else { throw Failure.selection }
        let initial = model.total
        try await capture("summary")
        host.setContentSize(NSSize(width: 860, height: 530))
        try await capture("summary-compact")
        host.setContentSize(NSSize(width: 1010, height: 660))

        model.openGroup(cache)
        try await waitForPage(model)
        guard model.smartPage == .category, model.moveSelection == nil, model.query.filter == .eligible,
              model.rows.items.count == 2,
              let item = model.rows.items.first(where: { !$0.picked }) else { throw Failure.scan }
        try await capture("category")
        model.select([item.id], true)
        try await waitForPage(model)
        model.change { $0.search = "preview" }
        try await waitForPage(model)
        let category = model.query
        model.review()
        try await waitForPage(model)
        guard model.smartPage == .review, model.rows.items.count == 3 else { throw Failure.selection }
        model.back()
        try await waitForPage(model)
        guard model.smartPage == .category, model.query == category,
              model.rows.items.map(\.id) == [item.id], model.rows.items.first?.picked == true
        else { throw Failure.selection }
        model.back()
        try await waitForPage(model)
        guard model.smartPage == .results, model.index === first,
              model.total.bytes == initial.bytes + item.allocated,
              model.groups.first(where: { $0.id == cache.id })?.selectedFiles == 2
        else { throw Failure.selection }
        try await capture("summary-return")
        model.openGroup(locked)
        try await waitForPage(model)
        guard model.smartPage == .category, model.query.filter == .all, model.rows.items.count == 1,
              !model.rows.items[0].selectable else { throw Failure.selection }
        model.back()
        try await waitForPage(model)
        model.toggleCategory(cache.id, false)
        try await waitForPage(model)
        guard model.total.count == 1 else { throw Failure.selection }
        model.resetSelection(suggested: true)
        try await waitForPage(model)
        guard model.total == initial else { throw Failure.selection }
        model.review()
        try await waitForPage(model)
        guard model.smartPage == .review, model.rows.items.count == 2,
              model.moveSelection?.total == initial else { throw Failure.selection }
        try await capture("review")
        model.back()
        try await waitForPage(model)
        model.resetSelection(suggested: false)
        try await waitForPage(model)
        guard model.moveSelection == nil else { throw Failure.selection }
        workspace.startCurrent()
        guard model.confirmRescan, model.smartPage == .results, model.index === first,
              model.total == .empty else { throw Failure.selection }
        model.confirmRescan = false
        try sample("Library/Logs/Another.log", 32_768)
        model.start(workspace)
        guard model.smartPage == .scanning, model.index == nil, model.groups.isEmpty else { throw Failure.scan }
        try await waitForPage(model)
        guard model.smartPage == .results, model.index !== first, model.total.count == 3,
              model.query == InventoryQuery() else { throw Failure.scan }
        workspace.startCurrent()
        guard model.smartPage == .scanning else { throw Failure.scan }
        model.stop()
        guard model.smartPage == .home, model.index == nil, model.total == .empty,
              workspace.scanning == nil else { throw Failure.scan }
        try await verifyQuickClean()
        model.areas = [.separate]
        workspace.startCurrent()
        try await waitForPage(model)
        guard model.smartPage == .results, model.groups.isEmpty else { throw Failure.scan }
        try await capture("summary-empty")
        model.invalidate()
        model.areas = SmartArea.defaults
        guard model.smartPage == .home, model.index == nil else { throw Failure.scan }
    }

    private func verifyQuickClean() async throws {
        let model = workspace.smart
        let bin = output.appendingPathComponent("TestBin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        func moveAndRestore(_ expected: Set<String>) async throws {
            guard model.smartPage == .results, let selection = model.moveSelection,
                  selection.total.count == expected.count else { throw Failure.selection }
            model.move(workspace, confirming: selection)
            guard model.moving, !model.reviewing, workspace.isOperating else { throw Failure.selection }
            let deadline = ContinuousClock.now + .seconds(15)
            while model.moving {
                guard ContinuousClock.now < deadline else { throw Failure.timeout }
                try await Task.sleep(for: .milliseconds(30))
            }
            guard !workspace.busy, model.result != nil, model.moveSelection == nil,
                  Set(try FileManager.default.contentsOfDirectory(atPath: bin.path)) == expected,
                  let batch = try await workspace.recovery.history().first,
                  batch.moved == expected.count, batch.total == expected.count,
                  try await workspace.recovery.restore(batch.id).moved == expected.count,
                  try FileManager.default.contentsOfDirectory(atPath: bin.path).isEmpty
            else { throw Failure.selection }
            model.invalidate()
        }

        workspace.startCurrent()
        try await waitForPage(model)
        guard let original = model.moveSelection else { throw Failure.selection }
        try await moveAndRestore(["image.cache", "Example.log", "Another.log"])
        workspace.startCurrent()
        try await waitForPage(model)
        guard let current = model.moveSelection else { throw Failure.selection }
        model.move(workspace, confirming: original)
        guard !model.moving, model.moveSelection == current else { throw Failure.selection }

        // Swap two files of identical size. Matching totals cannot reuse an earlier confirmation.
        model.toggleCategory("cache", false)
        try await waitForPage(model)
        model.toggleCategory("installers", true)
        try await waitForPage(model)
        guard current.total == model.total else { throw Failure.selection }
        model.move(workspace, confirming: current)
        guard !model.moving, !workspace.busy else { throw Failure.selection }
        try await moveAndRestore(["Utility.dmg", "Example.log", "Another.log"])
    }

    private func run() async throws {
        let home = output.appendingPathComponent("Sample", isDirectory: true)
        for symbol in Module.allCases.map(\.symbol) + SmartArea.allCases.map(\.symbol) {
            guard NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil
            else { throw Failure.snapshot }
        }
        guard workspace.smart.smartPage == .home, workspace.scanning == nil else { throw Failure.scan }
        try await capture("smart-intro")
        try await Task.sleep(for: .seconds(ScanTrail.duration))
        try await capture("smart")
        host.setContentSize(NSSize(width: 860, height: 530))
        try await capture("smart-compact")
        host.setContentSize(NSSize(width: 1010, height: 660))
        try await verifySmartNavigation()
        try await verifyStartupDisk()
        workspace.analyzeMac()
        guard workspace.files.scanning, !workspace.analyzeFolder(home.appendingPathComponent("invalid", isDirectory: false)),
              workspace.files.scanning, workspace.analyzeFolder(home), !workspace.files.wholeMac else { throw Failure.scan }
        try await waitForPage(workspace.files)
        guard workspace.files.trail.first?.url == home, !workspace.files.showMap,
              workspace.files.startup == nil else { throw Failure.scan }
        let local = workspace.files.index
        await workspace.clearStartupIndex { true }
        guard workspace.files.index === local else { throw Failure.scan }
        try await capture("analysis")
        workspace.files.showMap = true
        try await capture("map")
        workspace.files.showMap = false
        guard let directory = workspace.files.rows.items.first(where: { $0.name == "Downloads" }) else { throw Failure.scan }
        workspace.files.openFolder(directory)
        try await waitForPage(workspace.files)
        guard let first = workspace.files.rows.items.first(where: { $0.selectable }) else { throw Failure.selection }
        workspace.files.select([first.id],true)
        try await waitForPage(workspace.files)
        guard workspace.files.total.count == 1, workspace.files.moveSelection == nil else { throw Failure.selection }
        try await capture("folder")
        workspace.files.back()
        try await waitForPage(workspace.files)
        workspace.files.change { $0.mode = .selected }
        try await waitForPage(workspace.files)
        guard workspace.files.rows.items.count == 1 else { throw Failure.selection }
        workspace.module = .software
        workspace.software.load()
        let end = ContinuousClock.now + .seconds(15)
        while workspace.software.scanning {
            guard ContinuousClock.now < end else { throw Failure.timeout }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let app = workspace.software.rows.first, app.name == "Sample", app.removalIssue == nil
        else { throw Failure.scan }
        workspace.software.select([app.url])
        try await capture("software")
        guard workspace.software.selected.contains(app.url) else { throw Failure.selection }
        workspace.module = .tune
        try await Task.sleep(for: .milliseconds(400))
        try await capture("maintenance")
        guard workspace.maintenance.selected.isEmpty else { throw Failure.selection }
        workspace.module = .smart
        workspace.smart.invalidate()
        workspace.files.invalidate()
    }
}
