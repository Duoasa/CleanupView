import Foundation
import Observation

/// Smart Care is a self-contained, in-memory UI preview. No file URLs,
/// operating-system actions or application launches are part of this model.
@MainActor @Observable
final class CareSession {
    enum Stage: Equatable {
        case welcome, scanning, results, running, finished
    }

    private(set) var stage: Stage = .welcome
    private(set) var current: CareModule?
    private(set) var completed = Set<CareModule>()
    private(set) var skipped = Set<CareModule>()
    private(set) var selected = Set<String>()
    private(set) var excluded = Set<String>()
    private var scannedExclusions = Set<String>()
    private(set) var history: [Entry] = []
    private(set) var progress = 0.0
    private(set) var step = 0.0
    var review: CareModule?
    var confirmRestart = false
    var settings = false
    var log = false
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored let data: [CareModule: [CareGroup]]

    struct Entry: Identifiable {
        let id = UUID()
        let module: CareModule
        let title: String
        let amount: Int64
        let count: Int
    }

    init() {
        data = Dictionary(uniqueKeysWithValues: CareModule.allCases.map { ($0, $0.catalog) })
    }

    var busy: Bool { stage == .scanning || stage == .running }
    var hasScope: Bool {
        data.values.contains { $0.contains { !excluded.contains($0.id) } }
    }
    var runnable: [CareModule] {
        CareModule.allCases.filter { !skipped.contains($0) && !completed.contains($0) && !chosen($0).isEmpty }
    }
    var canAct: Bool {
        switch stage {
        case .welcome: hasScope
        case .results: !runnable.isEmpty
        case .finished: false
        default: true
        }
    }

    func groups(for module: CareModule) -> [CareGroup] {
        (data[module] ?? []).filter { !scannedExclusions.contains($0.id) }
    }

    func items(_ module: CareModule) -> [CareItem] {
        groups(for: module).flatMap(\.items).flatMap(\.leaves)
    }

    func chosen(_ module: CareModule) -> [CareItem] {
        items(module).filter { selected.contains($0.id) }
    }

    func isSelected(_ item: CareItem) -> Bool { selected.contains(item.id) }

    func toggle(_ item: CareItem) {
        let mode: CareSelection = item.leaves.allSatisfy { selected.contains($0.id) } ? .none : .all
        setSelection(item.leaves, mode: mode)
    }

    func setSelection(_ items: [CareItem], mode: CareSelection) {
        guard stage == .results else { return }
        var next = selected
        for item in items.flatMap(\.leaves) {
            if mode == .all || (mode == .recommended && item.recommended) {
                next.insert(item.id)
            } else {
                next.remove(item.id)
            }
        }
        selected = next
        if let review {
            if chosen(review).isEmpty { skipped.insert(review) }
            else { skipped.remove(review) }
        }
    }

    func toggleModule(_ module: CareModule) {
        guard stage == .results, !completed.contains(module), !groups(for: module).isEmpty else { return }
        if skipped.contains(module) || chosen(module).isEmpty {
            if chosen(module).isEmpty {
                setSelection(items(module), mode: .recommended)
                if chosen(module).isEmpty { setSelection(items(module), mode: .all) }
            }
            skipped.remove(module)
        } else {
            skipped.insert(module)
        }
    }

    func include(_ groups: [CareGroup], enabled: Bool) {
        let ids = Set(groups.map(\.id))
        if enabled { excluded.subtract(ids) } else { excluded.formUnion(ids) }
    }

    var settingsChanged: Bool { stage == .results && excluded != scannedExclusions }

    func activate() {
        guard review == nil, !log, !settings, !confirmRestart, canAct else { return }
        switch stage {
        case .welcome: scan()
        case .scanning, .running: stop()
        case .results: run()
        case .finished: break
        }
    }

    func startOver() {
        guard !busy else { return }
        if stage == .finished { reset() }
        else if stage == .results { confirmRestart = true }
    }

    func reset() {
        operation?.cancel()
        operation = nil
        confirmRestart = false
        review = nil
        stage = .welcome
        current = nil
        progress = 0
        step = 0
        completed = []
        skipped = []
        selected = []
        history = []
    }

    func scan() {
        guard hasScope, !busy else { return }
        reset()
        scannedExclusions = excluded
        let modules = CareModule.allCases.filter { !groups(for: $0).isEmpty }
        selected = Set(modules.flatMap { items($0) }.filter(\.recommended).map(\.id))
        skipped = Set(modules.filter { chosen($0).isEmpty })
        begin(modules, stage: .scanning)
    }

    private func run() {
        let modules = runnable
        guard !modules.isEmpty else { return }
        begin(modules, stage: .running)
    }

    func stop() {
        if stage == .scanning { reset(); return }
        guard stage == .running else { return }
        operation?.cancel()
        operation = nil
        current = nil
        stage = .results
    }

    private func begin(_ modules: [CareModule], stage: Stage) {
        operation?.cancel()
        self.stage = stage
        current = modules.first
        progress = 0
        step = 0
        operation = Task { [weak self] in
            for (index, module) in modules.enumerated() {
                guard !Task.isCancelled else { return }
                self?.current = module
                self?.step = 0
                let duration = stage == .scanning ? 1.46 : 1.26
                let start = ContinuousClock.now
                // Coarse updates drive text and state. The progress ring is
                // interpolated separately so a tick never rebuilds the scene.
                for tick in 1...20 {
                    let fraction = Double(tick) / 20
                    do { try await Task.sleep(until: start + .seconds(fraction * duration), clock: .continuous) }
                    catch { return }
                    guard !Task.isCancelled else { return }
                    self?.step = fraction
                    self?.progress = (Double(index) + fraction) / Double(modules.count)
                }
                if stage == .running { self?.record(module) }
                self?.completed.insert(module)
            }
            guard !Task.isCancelled else { return }
            if stage == .scanning { self?.completed = [] }
            self?.current = nil
            self?.stage = stage == .scanning ? .results : .finished
            self?.operation = nil
        }
    }

    private func record(_ module: CareModule) {
        for group in groups(for: module) {
            let included = group.items.flatMap(\.leaves).filter { selected.contains($0.id) }
            guard !included.isEmpty else { continue }
            history.append(Entry(module: module, title: group.name,
                                 amount: included.reduce(0) { $0 + $1.bytes }, count: included.count))
        }
    }
}
