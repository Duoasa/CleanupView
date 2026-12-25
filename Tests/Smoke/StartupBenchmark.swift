// Only built by scripts/startup-benchmark.sh. One explicit --run invokes
// the same sidebar action as the app, in a fresh process with a private index.
import AppKit
@testable import CleanupKit
import Darwin
import SwiftUI

@main @MainActor
final class StartupBenchmark {
    private static let args = Array(CommandLine.arguments.dropFirst())
    static let forceFull = args.last == "--force-full"
    private static var configured: ScanEngine?
    static var engine: ScanEngine {
        guard let configured else { exit(64) }
        return configured
    }

    private static func configure() -> Bool {
        guard args.count == (forceFull ? 4 : 3), args[0] == "--run",
              args[1] == "--cache-root", args[2].hasPrefix("/") else { return false }
        // Always create our own namespace, even if passed the system cache directory.
        let parent = URL(fileURLWithPath: args[2], isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let root = parent.appendingPathComponent("CleanupView-Benchmark", isDirectory: true)
        let tool = Bundle.main.bundleURL.appending(path: "Contents/Helpers/cleanup-scan", directoryHint: .notDirectory)
        let files = FileManager.default
        guard files.isExecutableFile(atPath: tool.path) else { return false }
        do {
            try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { return false }
        var metadata = stat()
        guard lstat(root.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR,
              metadata.st_uid == geteuid(), metadata.st_mode & 0o077 == 0,
              SnapshotStore(parent: root) != nil else { return false }
        configured = ScanEngine(tool: tool, cacheRoot: root)
        return true
    }

    static func main() {
        guard configure() else {
            print(#"{"status":"invalid_arguments_or_private_cache"}"#)
            exit(64)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let host = StartupBenchmark()
        host.window.contentView = NSHostingView(rootView: WorkspaceView().environment(host.workspace))
        host.window.orderBack(nil)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            let ok = await host.measure()
            host.workspace.files.invalidate()
            exit(ok ? 0 : 1)
        }
        app.run()
    }

    private let workspace = Workspace()
    private let window = NSWindow(contentRect: NSRect(x: -8100, y: -8100, width: 1080, height: 690),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)

    private var now: Double { ProcessInfo.processInfo.systemUptime * 1000 }
    private func layout() { window.contentView?.layoutSubtreeIfNeeded() }

    private func measure() async -> Bool {
        let model = workspace.files
        var memory = Memory()
        var history: Double?, drillable: Double?, space: Double?, details: Double?
        var peakGap = 0.0
        var timedOut = false
        let start = now
        workspace.selectModule(.files)
        guard let session = model.startup, model.scanning, model.wholeMac else {
            print(#"{"status":"startup_failed"}"#)
            return false
        }
        var last = start, nextMemorySample = start
        while model.scanning || model.loading {
            let tick = now
            peakGap = max(peakGap, tick - last)
            last = tick
            if tick - start > 600_000 {
                model.stop()
                timedOut = true
                break
            }
            if tick >= nextMemorySample {
                memory.sample()
                nextMemorySample = tick + 50
            }
            if history == nil, session.showingPrevious {
                layout()
                history = now - start
            }
            // A previous snapshot cannot satisfy this milestone. Leave focus
            // at root so every run measures exactly the same first page.
            if drillable == nil, !session.sealed, !session.spaceOnly, !session.showingPrevious,
               !session.here.blocked, session.frame?.items.contains(where: {
                   $0.id > 0 && $0.folder && !$0.blocked
               }) == true {
                layout()
                drillable = now - start
            }
            if model.pulse?.incremental == false && model.spaceElapsed == nil { space = nil }
            if space == nil, model.spaceElapsed != nil {
                layout()
                space = now - start
            }
            try? await Task.sleep(for: .milliseconds(4), tolerance: .milliseconds(1))
        }
        layout()
        let elapsed = now - start
        peakGap = max(peakGap, elapsed - (last - start))
        memory.sample()
        let pulse = model.pulse
        let ready = model.failure == nil && model.index != nil && model.canEdit && model.total == .empty
            && model.trail.count == 1 && model.rows.items.contains(where: \.canBrowse)
        if ready {
            details = elapsed
            if drillable == nil { drillable = elapsed }
        }
        // On small deltas the space and detail events can be consumed within
        // one MainActor turn. The first observable layout is then shared.
        if space == nil && model.spaceElapsed != nil { space = elapsed }
        let status = timedOut ? "timeout" : ready ? "ok" : session.spaceOnly ? "space_only" : "scan_failed"
        let result: [String: Any] = [
            "status": status,
            "force_full": Self.forceFull,
            "history_ms": rounded(history),
            "drillable_ms": rounded(drillable),
            "space_ready_ms": rounded(space),
            "details_ready_ms": rounded(details),
            "main_max_gap_ms": rounded(peakGap),
            "incremental": pulse?.incremental as Any,
            "persisted": pulse?.persisted as Any,
            "refreshed": pulse?.refreshed as Any,
            "reused_files_in_refreshed_dirs": pulse?.reusedFiles ?? 0,
            "files": pulse?.totals.files as Any,
            "directories": pulse?.directories as Any,
            "allocated_bytes": pulse?.totals.allocated as Any,
            "failures": pulse?.failures as Any,
            "placeholders": pulse?.placeholders as Any,
            "mounts": pulse?.mounts as Any,
            "host_peak_mib": rounded(memory.peak(RUSAGE_SELF)),
            "worker_peak_mib": rounded(memory.peak(RUSAGE_CHILDREN)),
            "combined_sampled_peak_mib": rounded(Double(memory.combined) / 1_048_576)
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: result, options: .sortedKeys) else {
            print(#"{"status":"invalid_metrics"}"#)
            return false
        }
        print(String(decoding: data, as: UTF8.self))
        return ready
    }

    private func rounded(_ value: Double?) -> Any {
        guard let value else { return NSNull() }
        return (value * 100).rounded() / 100
    }
}

// Darwin reports ru_maxrss in bytes. Child usage is available after waitpid.
// Also sample simultaneous RSS at 50 ms to avoid summing separate peaks.
private struct Memory {
    var host: UInt64 = 0
    var worker: UInt64 = 0
    var combined: UInt64 = 0

    private func resident(_ pid: pid_t) -> UInt64 {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return 0 }
        return info.pti_resident_size
    }

    mutating func sample() {
        let current = resident(getpid())
        var children = [pid_t](repeating: 0, count: 8)
        _ = children.withUnsafeMutableBytes { proc_listchildpids(getpid(), $0.baseAddress, Int32($0.count)) }
        let workers = children.filter { $0 > 0 }.map(resident).reduce(0, +)
        host = max(host, current)
        worker = max(worker, workers)
        combined = max(combined, current + workers)
    }

    func peak(_ source: Int32) -> Double? {
        var usage = rusage()
        let maximum = getrusage(source, &usage) == 0 ? UInt64(max(0, usage.ru_maxrss)) : 0
        let bytes = max(maximum, source == RUSAGE_SELF ? host : worker)
        return bytes == 0 ? nil : Double(bytes) / 1_048_576
    }
}
