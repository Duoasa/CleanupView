import CleanupKit
import Foundation
import Observation

enum SoftwareOrder: String, CaseIterable {
    case name = "名称"
    case space = "占用空间"
    case opened = "上次打开"
}

enum SoftwareFilter: String, CaseIterable {
    case all = "全部应用"
    case idle = "半年未打开"
    case active = "运行中"
}

struct SoftwareRequest: Identifiable {
    let id = UUID()
    let apps: [SoftwareApp]
    let data: [SoftwareData]
    var count: Int { apps.count + data.count }
    var allocated: Int64 {
        apps.reduce(0) { $0 + ($1.allocatedBytes ?? 0) } + data.reduce(0) { $0 + ($1.allocatedBytes ?? 0) }
    }
    var title: String {
        if apps.isEmpty { return "清理选中的应用数据？" }
        if apps.count == 1 { return "卸载“\(apps[0].name)”？" }
        return "卸载 \(apps.count) 个应用？"
    }
    var detail: String {
        if apps.isEmpty { return "只移走列出的项目，保留应用和其他数据。" }
        if data.isEmpty { return "仅移走应用本身，保留关联数据。" }
        return "所选数据和应用会分别移到废纸篓，可在操作记录中逐项恢复。"
    }
}

@MainActor @Observable
final class SoftwareModel {
    private let library: SoftwareLibrary
    init(library: SoftwareLibrary = SoftwareLibrary()) { self.library = library }

    private(set) var source: SoftwareSource = .installed
    private(set) var rows: [SoftwareApp] = []
    private(set) var finished = 0
    private(set) var skipped = 0
    private(set) var scanning = false
    private(set) var stopped = false
    private(set) var inspecting = false
    private(set) var readIssue: String?
    private(set) var inspectionIssue: String?
    private(set) var progress: String?
    private(set) var selected = Set<URL>()
    private(set) var relations: SoftwareRelations?
    private(set) var extra: SoftwareRelations?
    private(set) var checkingExtra = false
    var filter: SoftwareFilter = .all
    var checked = Set<URL>()
    var order: SoftwareOrder = .name
    var query = ""
    var result: String?

    @ObservationIgnored private var started = false
    @ObservationIgnored private var visiblePage = false
    @ObservationIgnored private var resumeWhenShown = false
    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private var inspection: Task<Void, Never>?
    @ObservationIgnored private var operation: Task<Void, Never>?

    var visible: [SoftwareApp] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let subset: [SoftwareApp]
        switch source == .installed ? filter : .all {
        case .all: subset = rows
        case .idle: subset = rows.filter(\.isUnused)
        case .active: subset = rows.filter(\.isRunning)
        }
        let matches = search.isEmpty ? subset : subset.filter {
            $0.name.localizedStandardContains(search) || $0.url.lastPathComponent.localizedStandardContains(search)
                || $0.identifier?.localizedStandardContains(search) == true
        }
        if order == .name || source == .discarded { return matches }
        if order == .opened {
            return matches.sorted { ($0.lastOpened ?? .distantPast) > ($1.lastOpened ?? .distantPast) }
        }
        return matches.sorted { ($0.allocatedBytes ?? -1) > ($1.allocatedBytes ?? -1) }
    }

    var selection: [SoftwareApp] { rows.filter { selected.contains($0.url) } }
    var canResume: Bool { !scanning && source == .installed && finished < rows.count }

    func load() {
        visiblePage = true
        if !started { refresh() }
        else if resumeWhenShown { resume() }
        resumeWhenShown = false
    }

    func hide() {
        visiblePage = false
        if scanning {
            resumeWhenShown = true
            if rows.isEmpty { started = false }
            stopScan()
        }
    }

    func invalidate() {
        guard started, operation == nil else { return }
        if visiblePage { refresh() }
        else {
            stopScan()
            select([])
            rows = []
            started = false
        }
    }

    func switchSource(_ next: SoftwareSource) {
        guard operation == nil, source != next else { return }
        source = next
        query = ""
        refresh()
    }

    func refresh() {
        guard operation == nil else { return }
        started = true
        stopScan()
        select([])
        rows = []
        skipped = 0
        finished = 0
        readIssue = nil
        beginScan(reload: true)
    }

    func resume() {
        guard operation == nil, canResume else { return }
        beginScan(reload: false)
    }

    private func beginScan(reload: Bool) {
        stopped = false
        scanning = true
        scan = Task(priority: .utility) {
            defer {
                if !Task.isCancelled { scanning = false; scan = nil }
            }
            do {
                try Task.checkCancellation()
                if reload {
                    let listing = try await library.list(source)
                    try Task.checkCancellation()
                    rows = listing.apps
                    skipped = listing.skipped
                }
                guard source == .installed else { return }
                let indexes = Dictionary(uniqueKeysWithValues: rows.indices.map { (rows[$0].url, $0) })
                var pending = IndexSet(rows.indices.filter { rows[$0].allocatedBytes == nil })
                var batch = [Int: SoftwareApp]()
                var deadline = ContinuousClock.now
                while let first = pending.first {
                    try Task.checkCancellation()
                    let selectedIndex = selected.lazy.compactMap { indexes[$0] }.first(where: pending.contains)
                    let i = selectedIndex ?? first
                    pending.remove(i)
                    let entry = try await library.measure(rows[i])
                    try Task.checkCancellation()
                    batch[i] = entry
                    // Bound SwiftUI publications for large inventories. The user's
                    // selected item does not wait for the next scheduled update.
                    if pending.isEmpty || ContinuousClock.now >= deadline || selected.count == 1 && selected.contains(entry.url) {
                        for (slot, measured) in batch { rows[slot] = measured }
                        finished += batch.count
                        batch.removeAll(keepingCapacity: true)
                        deadline = .now + .milliseconds(180)
                    }
                }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { readIssue = error.localizedDescription }
            }
        }
    }

    func stopScan() {
        if scanning { stopped = true }
        scan?.cancel()
        scan = nil
        scanning = false
    }

    func select(_ next: Set<URL>) {
        guard selected != next else { return }
        inspection?.cancel()
        inspection = nil
        inspecting = false
        selected = next
        checked.removeAll()
        relations = nil
        extra = nil
        checkingExtra = false
        inspectionIssue = nil
        guard next.count == 1, let item = rows.first(where: { next.contains($0.url) }) else { return }
        inspecting = true
        inspection = Task(priority: .utility) {
            defer {
                if !Task.isCancelled { inspecting = false; inspection = nil }
            }
            do {
                try await Task.sleep(for: .milliseconds(140))
                let linked = try await library.related(to: item)
                try Task.checkCancellation()
                relations = linked
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { inspectionIssue = error.localizedDescription }
            }
        }
    }

    func checkAdditionalLocations(_ app: SoftwareApp) {
        guard !inspecting, !checkingExtra, selected == [app.url] else { return }
        checkingExtra = true
        inspection = Task(priority: .utility) {
            defer {
                if !Task.isCancelled { checkingExtra = false; inspection = nil }
            }
            do {
                let more = try await library.additionalLocations(for: app)
                try Task.checkCancellation()
                extra = more
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { result = error.localizedDescription }
            }
        }
    }

    func filterSelection() {
        let current = selected.intersection(visible.map(\.url))
        if selected != current { select(current) }
    }

    func perform(_ request: SoftwareRequest, in workspace: Workspace) {
        guard operation == nil, !workspace.busy, workspace.beginOperation() else { return }
        let exclusions = workspace.protectedPaths
        stopScan()
        select([])
        progress = "正在核对所选项目…"
        operation = Task(priority: .utility) { [self] in
            defer {
                workspace.endOperation(filesChanged: true, softwareHandled: true)
                progress = nil
                operation = nil
                invalidate()
            }
            do {
                let summary = try await library.remove(request.apps, data: request.data, via: workspace.recovery,
                                                       protectedPaths: exclusions) { [weak self] n in
                    Task { @MainActor in
                        guard let self, self.operation != nil else { return }
                        self.progress = "正在处理 \(n)/\(request.count)"
                    }
                }
                result = summary.message + (summary.skipped > 0 || summary.uncertain > 0 ? "请在操作记录中查看详情。" : "")
            } catch is CancellationError { result = "操作已停止。" }
            catch { result = error.localizedDescription }
        }
    }

    func stopOperation() { operation?.cancel() }
}
