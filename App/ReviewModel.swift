import AppKit
import CleanupKit
import Observation
import SwiftUI

private struct ActiveApplication: LocalizedError {
    var errorDescription: String? { "相关应用正在运行，已跳过。" }
}

@MainActor @Observable
final class ReviewModel {
    enum SmartPage { case home, scanning, results, category, review }

    struct MoveSelection: Equatable {
        let total: SelectionTotal
        fileprivate let revision: UUID
        fileprivate let reviewing: Bool
    }

    let smart: Bool
    private let disk: StartupDisk
    @ObservationIgnored private var lastProfile: DiskProfile?
    private(set) var hasStarted = false
    var wholeMac: Bool { !smart && (folder == nil || folder?.path == "/") }
    var areas = SmartArea.defaults
    var projects = [URL]()
    var folder: URL?
    private(set) var scanning = false
    private(set) var loading = false
    private(set) var editing = false
    private(set) var moving = false
    private(set) var processed = 0
    private(set) var total = SelectionTotal.empty
    private var selectionRevision = UUID()
    private(set) var pulse: ScanPulse?
    private(set) var spaceElapsed: Duration?
    private(set) var scanElapsed: Duration?
    private(set) var startup: StartupSession?
    private(set) var index: FileIndex?
    private(set) var groups = [IndexGroup]()
    private(set) var trail = [IndexedItem]()
    private(set) var returnTarget: Int64?
    @ObservationIgnored private var ancestorQueries = [InventoryQuery]()
    private(set) var rows = InventoryPage.empty
    private(set) var issues = [ScanIssue]()
    private(set) var result: String?
    private(set) var changes: FolderChanges?
    @ObservationIgnored private var lastFolder: FolderSnapshot?
    private(set) var reviewing = false
    var confirmRescan = false
    private var selectionAdjusted = false
    var showMap = false
    var query = InventoryQuery()
    var hasMap: Bool {
        !smart && !reviewing && query.mode == .folder && query.search.isEmpty &&
        query.sort == .size && query.page == 0
    }
    var failure: String?
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var lookup: Task<Void, Never>?
    @ObservationIgnored private var edit: Task<Void,Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var queryToken = UUID()
    @ObservationIgnored private var previous: InventoryQuery?

    init(smart: Bool, disk: StartupDisk = .current) {
        self.smart = smart
        self.disk = disk
    }
    var overview: Bool { smart && query.category == nil && !reviewing }
    // Derive navigation from the live scan and query so back never starts a scan.
    var smartPage: SmartPage? {
        guard smart, !moving, result == nil else { return nil }
        if scanning { return .scanning }
        guard index != nil else { return .home }
        if reviewing { return .review }
        return overview ? .results : .category
    }
    var backTitle: String {
        if reviewing && previous?.category != nil { return "返回分类" }
        return "返回结果"
    }
    var canStart: Bool { !smart || !areas.isEmpty || !projects.isEmpty }
    var canEdit: Bool { !loading && !editing && !moving && !scanning && startup == nil }
    var title: String { smart ? "智能清理" : "文件分析" }

    // Only smart results may bypass the full review. A category shows a
    // subset of the selection, and must never authorize a cross-category move.
    var moveSelection: MoveSelection? {
        guard index != nil, canEdit, total.count > 0, reviewing || smartPage == .results else { return nil }
        return MoveSelection(total: total, revision: selectionRevision, reviewing: reviewing)
    }

    func homeProfile(pins: [String]) async -> DiskProfile? {
        let profile: DiskProfile?
        if wholeMac, let index {
            profile = try? await index.diskProfile()
        } else {
            profile = await ScanEngine().lastDiskProfile(for: disk, pins: pins, reusing: lastProfile)
        }
        guard !Task.isCancelled else { return nil }
        lastProfile = profile
        return profile
    }

    func invalidate(keepComparison: Bool = false) {
        guard !moving else { return }
        if !keepComparison {
            lastProfile = nil
            lastFolder = nil
            folder = nil
            showMap = false
        }
        changes = nil
        generation = UUID()
        queryToken = UUID()
        run?.cancel()
        startup?.cancel()
        startup = nil
        lookup?.cancel()
        edit?.cancel()
        run = nil
        edit = nil
        lookup = nil
        pulse = nil
        spaceElapsed = nil
        scanElapsed = nil
        index = nil
        groups = []
        issues = []
        trail = []
        returnTarget = nil
        ancestorQueries.removeAll()
        rows = .empty
        total = .empty
        selectionRevision = UUID()
        query = InventoryQuery()
        previous = nil
        reviewing = false
        selectionAdjusted = false
        confirmRescan = false
        loading = false
        editing = false
        scanning = false
        failure = nil
        result = nil
    }

    private static func activeApps() -> [String] {
        #if CLEANUPVIEW_SAMPLE
        return []
        #else
        var tokens = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            for token in [app.bundleIdentifier, app.localizedName, app.bundleURL?.deletingPathExtension().lastPathComponent] {
                if let token, !token.isEmpty { tokens.insert(token.lowercased()) }
            }
        }
        if tokens.contains("com.google.chrome") { tokens.insert("chrome") }
        if tokens.contains("com.microsoft.edgemac") { tokens.insert("microsoft edge") }
        if tokens.contains("com.brave.browser") { tokens.insert("brave-browser") }
        return Array(tokens)
        #endif
    }

    func requestRescan(_ workspace: Workspace) {
        guard !workspace.busy, workspace.panel == nil, canStart else { return }
        if smart && index != nil {
            guard canEdit else { return }
            if selectionAdjusted {
                confirmRescan = true
                return
            }
        }
        start(workspace)
    }

    func start(_ workspace: Workspace, forceFull: Bool = false) {
        guard !workspace.busy, canStart else { return }
        let plan: ScanPlan
        #if CLEANUPVIEW_SAMPLE
        guard smart else { return }
        plan = SampleDisk.plan(areas: areas, pins: workspace.protectedPaths)
        #else
        if smart {
            plan = .smart(areas: areas, projects: projects, pins: workspace.protectedPaths,
                          active: Self.activeApps(), home: workspace.smartHome)
        } else if wholeMac {
            plan = disk.plan(pins: workspace.protectedPaths)
        } else if let folder {
            plan = ScanPlan(roots: [ScanRoot(folder,.analysis)], pins: workspace.protectedPaths)
        } else { return }
        #endif
        if !smart && (index == nil || trail.first?.url.path != plan.roots.first?.path) {
            showMap = wholeMac
        }
        hasStarted = true
        invalidate(keepComparison: !smart)
        scanning = true
        let session = wholeMac ? StartupSession(root: plan.roots[0].path) : nil
        startup = session
        let token = generation
        let started = ContinuousClock.now
        let consume: @MainActor @Sendable () async -> Void = { [self] in
            defer {
                if token == generation {
                    if session?.spaceOnly != true {
                        session?.cancel()
                        startup = nil
                    }
                    scanning = false
                    run = nil
                }
            }
            do {
                guard token == generation, !Task.isCancelled else { return }
                for try await event in ScanEngine().scan(plan, focus: session?.focus, forceFull: forceFull) {
                    guard token == generation, !Task.isCancelled else { return }
                    switch event {
                    case .progress(let update):
                        if pulse?.incremental == true && update.incremental == false {
                            session?.restartFull()
                            spaceElapsed = nil
                        }
                        pulse = update
                        if session != nil, spaceElapsed == nil, update.spaceReady == true, update.live?.historical != true {
                            spaceElapsed = started.duration(to: .now)
                        }
                        if let session, update.detailUnavailable == true {
                            session.finishSpaceOnly(update.live)
                            return
                        }
                        session?.receive(update.live)
                    case .ready(let update, let database):
                        #if CLEANUPVIEW_SAMPLE
                        // The tiny fixture finishes within a frame. Show one full sweep.
                        try await Task.sleep(until: started + .seconds(ScanTrail.period), clock: .continuous)
                        #endif
                        let page = try await database.presentation(smart: smart)
                        guard token == generation, !Task.isCancelled else { return }
                        let root = page.root
                        var path = root.map { [$0] } ?? []
                        var initial = page.query
                        if let session, let root {
                            (path, initial) = try await session.destination(in: database, root: root)
                        }
                        let firstPage = initial == page.query ? page.rows : try await database.page(initial)
                        guard token == generation, !Task.isCancelled else { return }
                        // Install only authoritative index rows and reconstruct every
                        // back step, including those entered while scanning.
                        changes = page.snapshot?.changes(from: lastFolder)
                        lastFolder = page.snapshot
                        pulse = update
                        groups = page.groups
                        total = page.total
                        issues = page.issues
                        trail = path
                        ancestorQueries = path.dropLast().map { item in
                            var ancestor = InventoryQuery()
                            ancestor.folder = item
                            return ancestor
                        }
                        query = initial
                        rows = firstPage
                        index = database
                        if session != nil { scanElapsed = started.duration(to: .now) }
                        // The worker has exited and the index is final. Run the
                        // deferred state transition in this same main-actor turn.
                        return
                    }
                }
            } catch {
                if token == generation && !Task.isCancelled { failure = error.localizedDescription }
            }
        }
        // Start the detached scanner before SwiftUI lays out the next
        // module. Only subscription runs here. I/O stays off the main actor.
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            run = Task.immediate(priority: .utility, operation: consume)
            return
        }
        #endif
        run = Task(priority: .utility, operation: consume)
    }

    func reload(debounce: Bool = false, returningTo itemID: Int64? = nil) {
        guard let index else { return }
        lookup?.cancel()
        queryToken = UUID()
        let token = queryToken
        let state = query
        let summary = overview
        loading = true
        lookup = Task(priority: .userInitiated) {
            defer { if token == queryToken { loading = false; lookup = nil } }
            do {
                if debounce { try await Task.sleep(for: .milliseconds(170)) }
                if summary {
                    let stats = try await index.groups()
                    if token == queryToken { groups = stats }
                } else {
                    let page = try await index.page(state)
                    guard token == queryToken else { return }
                    if page.items.isEmpty && state.page > 0 {
                        query.page -= 1
                        reload()
                    } else {
                        returnTarget = itemID
                        rows = page
                    }
                }
            } catch {
                if token == queryToken && !Task.isCancelled {
                    rows = .empty
                    failure = error.localizedDescription
                }
            }
        }
    }

    func change(_ update: (inout InventoryQuery) -> Void, debounce: Bool = false) {
        query.page = 0
        update(&query)
        reload(debounce: debounce)
    }

    func openGroup(_ group: IndexGroup) {
        guard smartPage == .results, canEdit else { return }
        query = InventoryQuery()
        query.category = group.id
        query.mode = .files
        query.filter = group.eligibleFiles > 0 ? .eligible : .all
        rows = .empty
        reload()
    }

    func openFolder(_ item: IndexedItem) {
        guard canEdit, !smart, !reviewing, item.canBrowse,
              rows.items.contains(where: { $0.id == item.id }) else { return }
        ancestorQueries.append(query)
        trail.append(item)
        query = InventoryQuery()
        query.folder = item
        reload()
    }

    func back(to depth: Int? = nil) {
        var target: Int64?
        if reviewing {
            rows = .empty
            reviewing = false
            query = previous ?? InventoryQuery()
            previous = nil
        } else if smart {
            query = InventoryQuery()
        } else {
            let count = max(1, depth ?? trail.count - 1)
            guard count < trail.count, ancestorQueries.indices.contains(count - 1) else { return }
            // A deep breadcrumb also restores the saved page, sort order and filter.
            target = trail[count].id
            query = ancestorQueries[count - 1]
            ancestorQueries.removeSubrange((count - 1)...)
            trail.removeSubrange(count...)
        }
        reload(returningTo: target)
    }

    func review() {
        guard canEdit, !reviewing, total.count > 0 else { return }
        previous = query
        query = InventoryQuery()
        query.mode = .selected
        reviewing = true
        rows = .empty
        reload()
    }

    func select(_ ids: [Int64], _ chosen: Bool) {
        modify { try await $0.set(ids, selected: chosen) }
    }

    func toggleCategory(_ name: String, _ chosen: Bool) {
        modify { try await $0.setCategory(name, selected: chosen) }
    }

    func resetSelection(suggested: Bool) {
        modify(adjusted: !suggested) { try await $0.resetSelection(suggested: suggested) }
    }

    private func modify(adjusted: Bool = true,
                        _ update: @escaping @Sendable (FileIndex) async throws -> SelectionTotal) {
        guard let index, canEdit else { return }
        selectionRevision = UUID()
        editing = true
        let token = generation
        edit = Task {
            defer { if token == generation { editing = false; edit = nil } }
            do {
                let amount = try await update(index)
                guard token == generation else { return }
                if smart { selectionAdjusted = adjusted }
                total = amount
                reload()
            } catch { if token == generation { failure = error.localizedDescription } }
        }
    }

    func move(_ workspace: Workspace, confirming selection: MoveSelection) {
        // A different set of files can have the same count and byte total.
        guard let index, moveSelection == selection, workspace.panel == nil,
              workspace.beginOperation() else { return }
        moving = true
        processed = 0
        let selectedCount = total.count
        let batch = UUID()
        let exclusions = workspace.protectedPaths
        let recovery = workspace.recovery
        run = Task {
            var moved = 0, skipped = 0, uncertain = 0
            var cursor: Int64 = 0
            var issue: String?
            do {
                while !Task.isCancelled {
                    let chunk = try await index.candidates(after: cursor)
                    guard let last = chunk.last else { break }
                    let offset = processed
                    let active = Set(Self.activeApps())
                    let checkRunning = smart
                    let summary = try await recovery.move(chunk.map { $0.1 }, title: title, protectedPaths: exclusions,
                        validate: { file in
                            if checkRunning && file.url.pathComponents.contains(where: { active.contains($0.lowercased()) }) {
                                throw ActiveApplication()
                            }
                        }, batchID: batch) { [weak self] completed in
                        if completed % 32 == 0 || offset + completed == selectedCount {
                            Task { @MainActor in
                                guard let self, self.moving else { return }
                                self.processed = max(self.processed,offset + completed)
                            }
                        }
                    }
                    moved += summary.moved
                    skipped += summary.skipped
                    uncertain += summary.uncertain
                    processed = offset + chunk.count
                    cursor = last.0
                    if summary.cancelled { break }
                }
            } catch is CancellationError {
            } catch { issue = error.localizedDescription }
            let stopped = Task.isCancelled
            moving = false
            workspace.endOperation(filesChanged: true)
            invalidate()
            var pieces = ["已将 \(moved) 项移到废纸篓"]
            if stopped { pieces.insert("已停止", at: 0) }
            if skipped > 0 { pieces.append("跳过 \(skipped) 项") }
            if uncertain > 0 { pieces.append("\(uncertain) 项需在访达核对") }
            if let issue { pieces.append(issue) }
            result = pieces.joined(separator: "，")
        }
    }

    func stop() {
        if moving { run?.cancel() } else { invalidate() }
    }
}

// Read the first screen in one turn on the SQLite actor. The main actor
// keeps accepting navigation until the completed page is ready for handoff.
private struct InitialPresentation: Sendable {
    let root: IndexedItem?
    let query: InventoryQuery
    let rows: InventoryPage
    let snapshot: FolderSnapshot?
    let groups: [IndexGroup]
    let total: SelectionTotal
    let issues: [ScanIssue]
}

private extension FileIndex {
    func presentation(smart: Bool) throws -> InitialPresentation {
        let folder = smart ? nil : try root()
        var query = InventoryQuery()
        query.folder = folder
        return try InitialPresentation(root: folder, query: query, rows: smart ? .empty : page(query),
                                       snapshot: smart ? nil : folderSnapshot(),
                                       groups: smart ? groups() : [], total: selection(), issues: issues())
    }
}
