import CleanupKit
import Foundation
import Observation

/// Navigation that lives for exactly one read-only scan. Nothing here can be
/// converted into a selection. At handoff the completed index supplies all rows.
@MainActor @Observable
final class StartupSession {
    enum Tab: String, CaseIterable {
        case directory = "当前目录"
        case largest = "最大文件"
    }

    struct Place: Identifiable, Equatable {
        let id: Int64
        let title: String
        let path: String
        var finished = false
        var partial = false
        var blocked = false
    }

    let focus = ScanFocus()
    private(set) var trail: [Place]
    private(set) var tab: Tab = .directory
    private(set) var frame: StartupFrame?
    private(set) var largest = [StartupFile]()
    private(set) var previous: StartupFrame?
    private var comparing = false
    private(set) var sealed = false
    private(set) var spaceOnly = false
    @ObservationIgnored private var recent = [StartupFrame]()

    init(root: String) {
        trail = [Place(id: 1, title: "整个 Mac", path: root)]
    }

    var here: Place { trail[trail.count - 1] }
    var hasPrevious: Bool { tab == .directory && trail.count == 1 && !here.blocked && previous != nil }
    var showingPrevious: Bool { hasPrevious && (comparing || (!here.finished && (frame?.items.isEmpty ?? true))) }

    func showPrevious(_ value: Bool) {
        guard !sealed, hasPrevious, here.finished || frame?.items.isEmpty == false else { return }
        comparing = value
    }

    func receive(_ update: StartupFrame?) {
        guard !sealed, !spaceOnly, let update else { return }
        // Identifiers can recur in successive snapshots. Never use a previous
        // row as a live destination, even when both the id and path match.
        if update.historical == true {
            guard update.id == trail.first?.id, update.path == trail.first?.path,
                  !update.blocked, !update.items.isEmpty else { return }
            if previous != update { previous = update }
            return
        }
        guard update.id == here.id, update.path == here.path else { return }
        if frame != update { frame = update }
        if largest != update.largest { largest = update.largest }
        updateStatus(update)
    }

    /// If the worker discards an incremental update, all its live directory
    /// IDs may be reassigned during the full scan.
    func restartFull() {
        guard !sealed, !spaceOnly else { return }
        resetToRoot()
        focus.view(here.id)
    }

    private func resetToRoot() {
        let root = trail[0]
        trail = [Place(id: root.id, title: root.title, path: root.path)]
        previous = nil
        comparing = false
        recent.removeAll()
        frame = nil
        largest = []
    }

    /// A failed detail index leaves a usable space result but no worker to
    /// answer further directory requests. Keep only this run's root preview.
    func finishSpaceOnly(_ update: StartupFrame?) {
        guard !sealed, !spaceOnly, let root = trail.first else { return }
        let fallback = frame?.id == root.id ? frame : recent.first { $0.id == root.id }
        resetToRoot()
        if update?.historical != true { receive(update) }
        if frame == nil { receive(fallback) }
        spaceOnly = true
    }

    private func updateStatus(_ update: StartupFrame) {
        // A queued folder may become unavailable after it was opened. Keep
        // that state even when briefly reusing a frame during back navigation.
        var place = here
        place.finished = place.finished || update.finished || update.blocked
        place.partial = place.partial || update.partial || update.blocked
        place.blocked = place.blocked || update.blocked
        if place != here { trail[trail.count - 1] = place }
    }

    func select(_ tab: Tab) {
        guard !sealed else { return }
        comparing = false
        self.tab = tab
    }

    func enter(_ id: Int64) {
        guard !sealed, !spaceOnly, !here.blocked, tab == .directory, !showingPrevious,
              id > 0, !trail.contains(where: { $0.id == id }),
              let item = frame?.items.first(where: { $0.id == id }), item.folder, !item.blocked else { return }
        let path = (here.path == "/" ? "/" : here.path + "/") + item.name
        trail.append(Place(id: id, title: item.name.analysisName, path: path,
                           finished: item.finished, partial: item.partial))
        requestCurrent()
    }

    func back(to depth: Int? = nil) {
        guard !sealed, trail.count > 1 else { return }
        let count = depth ?? trail.count - 1
        guard count > 0, count < trail.count else { return }
        tab = .directory
        trail.removeSubrange(count...)
        requestCurrent()
    }

    private func requestCurrent() {
        // Reuse only a few frames from this scan for instantaneous back navigation.
        if let frame {
            recent.removeAll { $0.id == frame.id }
            recent.append(frame)
            if recent.count > 3 { recent.removeFirst() }
        }
        frame = recent.first { $0.id == here.id && $0.path == here.path }
        if let frame { updateStatus(frame) }
        focus.view(here.id)
    }

    func cancel() {
        sealed = true
    }

    /// Stop accepting taps while the actor resolves the final page. Any folder
    /// no longer present in the snapshot falls back to its nearest known parent.
    func destination(in index: FileIndex, root: IndexedItem) async throws -> (trail: [IndexedItem], query: InventoryQuery) {
        sealed = true
        var query = InventoryQuery()
        query.folder = root
        if tab == .largest {
            query.mode = .largest
            query.minimumBytes = 10_000_000
        } else {
            for position in trail.dropFirst().reversed() where !position.blocked {
                try Task.checkCancellation()
                let path = try await index.breadcrumb(to: position.id)
                guard path.first?.id == root.id, path.last?.id == position.id,
                      path.last?.url.path == position.path, path.allSatisfy(\.canBrowse) else { continue }
                query.folder = path.last
                return (path, query)
            }
        }
        return ([root], query)
    }
}
