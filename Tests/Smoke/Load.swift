// A release-optimized host for the real SwiftUI workspace and scanner.
// The Python driver owns the temporary tree. This process only reads it.
import AppKit
import CleanupKit
import SwiftUI

@main @MainActor
final class LoadPreview {
    private let workspace = Workspace()
    private let window = NSWindow(contentRect: NSRect(x: -8100, y: -8100, width: 1010, height: 660),
                                  styleMask: [.titled,.closable,.resizable], backing: .buffered, defer: false)
    private var gaps = [Double]()
    private var clock: Double { ProcessInfo.processInfo.systemUptime * 1000 }
    private enum Failure: Error { case unexpectedFixture, timeout, scan, selection, search, cancelled }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let preview = LoadPreview()
        preview.workspace.module = .files
        preview.window.contentView = NSHostingView(rootView: WorkspaceView().environment(preview.workspace))
        preview.window.orderBack(nil)
        Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(350))
                try await preview.exercise()
                print("UI load test passed")
                exit(0)
            } catch {
                print("UI load test failed", error)
                exit(1)
            }
        }
        app.run()
    }

    private func waitForPage() async throws {
        let model = workspace.files
        let end = clock + 30_000
        while model.scanning || model.loading || model.editing {
            guard clock < end else { throw Failure.timeout }
            try await Task.sleep(for: .milliseconds(4))
        }
        guard model.index != nil, model.failure == nil else { throw Failure.scan }
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func exercise() async throws {
        let args = CommandLine.arguments
        guard args.count == 3, let count = Int(args[2]), count >= 10000 else { throw Failure.unexpectedFixture }
        let root = URL(fileURLWithPath: args[1], isDirectory: true)
        guard root.lastPathComponent == "Files",
              root.deletingLastPathComponent().lastPathComponent.hasPrefix("CleanupViewBench-")
        else { throw Failure.unexpectedFixture }
        let model = workspace.files
        model.folder = root
        let probe = Task { @MainActor in
            var previous = clock
            while !Task.isCancelled {
                try await Task.sleep(for: .milliseconds(8), tolerance: .milliseconds(1))
                let now = clock
                gaps.append(now - previous)
                previous = now
            }
        }
        defer { probe.cancel(); model.invalidate() }
        var elapsed = [Double]()
        for _ in 0..<3 {
            let start = clock
            model.start(workspace)
            try await waitForPage()
            elapsed.append(clock - start)
            guard model.pulse?.totals.files == count, model.rows.items.count == 100,
                  model.total.count == 0, let directory = model.rows.items.first, directory.isFolder
            else { throw Failure.scan }
            model.openFolder(directory)
            try await waitForPage()
            guard let item = model.rows.items.first(where: { $0.selectable }) else { throw Failure.selection }
            model.select([item.id], true)
            try await waitForPage()
            model.back()
            try await waitForPage()
            guard model.rows.hasNext else { throw Failure.scan }
            model.query.page += 1
            model.reload()
            try await waitForPage()
            guard model.rows.items.first?.id != directory.id else { throw Failure.scan }
            model.change { $0.sort = .name; $0.search = "Folder-"; $0.page = 1 }
            try await waitForPage()
            let saved = model.query
            guard let second = model.rows.items.last, second.isFolder else { throw Failure.scan }
            model.openFolder(second)
            try await waitForPage()
            guard model.trail.last?.id == second.id else { throw Failure.scan }
            model.back()
            try await waitForPage()
            guard model.query == saved, model.returnTarget == second.id,
                  model.rows.items.last?.id == second.id else { throw Failure.search }
            model.change { $0.mode = .files; $0.sort = .name; $0.search = "" }
            try await waitForPage()
            for term in ["File", "File-0", "File-774", "File-7789.log"] {
                model.change { $0.search = term }
                try await Task.sleep(for: .milliseconds(3))
            }
            try await waitForPage()
            guard model.rows.items.map(\.name) == ["File-7789.log"] else { throw Failure.search }
            model.review()
            try await waitForPage()
            guard model.total.count == 1, model.rows.items.first?.id == item.id else { throw Failure.selection }
        }
        model.start(workspace)
        try await Task.sleep(for: .milliseconds(25))
        model.stop()
        try await Task.sleep(for: .milliseconds(100))
        guard !model.scanning, model.index == nil, model.failure == nil, !gaps.isEmpty else { throw Failure.cancelled }
        let sorted = gaps.sorted()
        print("Model first page (ms)", elapsed.map { Int($0.rounded()) })
        print(String(format: "Main actor 8 ms probe, %d samples, p95 %.2f ms, max %.2f ms",
                     sorted.count, sorted[(sorted.count - 1) * 95 / 100], sorted.last!))
    }
}
