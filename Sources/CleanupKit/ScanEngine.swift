import AppKit
import Darwin
import Foundation

public enum InventoryError: LocalizedError {
    case notInstalled, invalid, space, interrupted, damaged, request, unavailable
    public var errorDescription: String? {
        switch self {
        case .notInstalled: "找不到扫描组件，请重新构建或安装 CleanupView。"
        case .invalid: "扫描未完成，请检查磁盘空间和文件夹权限后重试。"
        case .space: "临时索引所需的磁盘空间不足。请选择较小的文件夹。"
        case .interrupted: "扫描意外中断，请重试。"
        case .damaged: "无法读取本次扫描，请重新扫描。"
        case .request: "请选择至少一个扫描位置。"
        case .unavailable: "无法读取所选位置。请检查文件夹是否存在及其访问权限。"
        }
    }
}

public enum InventoryEvent: Sendable {
    case progress(ScanPulse)
    case ready(ScanPulse, FileIndex)
}

public struct ScanEngine: Sendable {
    private struct Request: Encodable {
        let database: String
        let roots: [ScanRoot]
        let pins: [String]
        let active: [String]
        let home: String?
        let interactive: Bool
        let reducedLoad: Bool
        let generation: String
        let previous: String?
        let changes: [DirectoryChange]?
        let cache: String?
    }
    private struct Manifest: Codable {
        let version: Int
        let token: String
        let root: String
        let home: String?
        let pins: [String]
        let active: [String]
        let checkpoint: DirectoryCheckpoint
        let preview: RootPreview?

        func matches(_ plan: ScanPlan) -> Bool {
            version == 3 && root == plan.roots.first?.path && home == plan.home &&
                pins == plan.pins.sorted() && active == plan.active.sorted()
        }
    }

    /// A bounded version of the previous space map. It has no file paths,
    /// selection policy or move tickets. A saved hint cannot become a live row.
    private struct RootPreview: Codable {
        let items: [StartupEntry]
        let more: Bool
        let partial: Bool
        let totals: DiskUsage

        init?(_ pulse: ScanPulse, root: String) {
            guard pulse.spaceReady == true, let frame = pulse.live, frame.id == 1,
                  frame.path == root, frame.finished, !frame.blocked, frame.historical != true,
                  !frame.items.isEmpty, frame.items.count <= 100 else { return nil }
            items = frame.items
            more = frame.more
            partial = frame.partial
            totals = pulse.totals
        }

        func historical(root: String) -> ScanPulse? {
            guard !items.isEmpty, items.count <= 100, Set(items.map(\.id)).count == items.count,
                  items.allSatisfy({ $0.bytes >= 0 && $0.files >= 0 && $0.name.utf8.count <= 1024 }) else { return nil }
            let frame = StartupFrame(id: 1, path: root, items: items, more: more, largest: [],
                                     finished: true, partial: partial, historical: true)
            return ScanPulse(totals: totals, directories: 0, failures: 0, placeholders: 0, links: 0,
                             duplicates: 0, mounts: 0, omitted: 0, current: nil, completed: false,
                             indexing: false, groups: [:], largest: [], live: frame, incremental: true,
                             refreshed: nil, spaceReady: false, detailUnavailable: false, persisted: nil)
        }
    }

    private let tool: URL
    private let cacheRoot: URL?

    public init() {
        tool = Bundle.main.bundleURL.appending(path: "Contents/Helpers/cleanup-scan", directoryHint: .notDirectory)
        cacheRoot = nil
    }

    init(tool: URL, cacheRoot: URL? = nil) {
        self.tool = tool
        self.cacheRoot = cacheRoot
    }

    /// Read only a matching, completed whole-disk snapshot. Opening the home page
    /// must not start the worker, replay the journal or publish a new generation.
    public func lastDiskProfile(for disk: StartupDisk, pins: [String],
                                reusing previous: DiskProfile? = nil) async -> DiskProfile? {
        let store: SnapshotStore?
        if let cacheRoot {
            store = SnapshotStore(parent: cacheRoot, createIfMissing: false)
        } else {
            store = disk.isSystemDisk ? SnapshotStore(createIfMissing: false) : nil
        }
        guard !Task.isCancelled, let store, let prior = store.manifest(),
              let saved = try? JSONDecoder().decode(Manifest.self, from: prior),
              saved.matches(disk.plan(pins: pins)), saved.checkpoint.matches(root: saved.root) else { return nil }
        if let previous, previous.generation == saved.token { return previous }
        guard let scratch = try? ScanScratch(), store.restore(into: scratch.directory, matching: prior),
              let index = try? FileIndex(scratch, expectedGeneration: saved.token) else { return nil }
        return try? await index.diskProfile()
    }

    public static func clearStartupIndex() async -> Bool {
        await Task.detached(priority: .utility) {
            guard let store = SnapshotStore() else { return false }
            let cleared = store.clear()
            // Also retire the previous release's display-only summaries.
            await StartupCache().clear()
            return cleared
        }.value
    }

    private typealias Sink = AsyncThrowingStream<InventoryEvent, Error>.Continuation

    public func scan(_ plan: ScanPlan, focus: ScanFocus? = nil,
                     forceFull: Bool = false) -> AsyncThrowingStream<InventoryEvent, Error> {
        let startup = plan.roots.count == 1 && plan.roots.first?.source == .startupDisk
        let control = startup ? focus : nil
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(3)) { continuation in
            let reader = Task.detached(priority: .utility) {
                do {
                    for attempt in 0...1 {
                        let process = Process()
                        do {
                            try await withTaskCancellationHandler {
                                try await ScanIO().consume {
                                    try run(plan, process, control, continuation, startup: startup,
                                            forceFull: forceFull || attempt > 0)
                                }
                            } onCancel: {
                                if process.isRunning { process.terminate() }
                            }
                            break
                        } catch Restart.full where attempt == 0 {
                            try Task.checkCancellation()
                            control?.view(1)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
    }

    private enum Restart: Error { case full }

    private func run(_ plan: ScanPlan, _ process: Process, _ control: ScanFocus?, _ sink: Sink,
                     startup: Bool, forceFull: Bool) throws {
        try Task.checkCancellation()
        guard let root = plan.roots.first?.path else { throw InventoryError.request }
        guard FileManager.default.isExecutableFile(atPath: tool.path) else { throw InventoryError.notInstalled }
        // Keep synthetic volumes and their event barrier under the same
        // private fixture parent. A real Mac always uses Darwin temporary storage.
        let scratch = try ScanScratch(temporaryDirectory:
            (root != "/" ? cacheRoot : nil) ?? FileManager.default.temporaryDirectory)
        let system = ProcessInfo.processInfo
        let reducedLoad = system.isLowPowerModeEnabled || [.serious, .critical].contains(system.thermalState)
        let store: SnapshotStore?
        if !startup { store = nil }
        else if let cacheRoot { store = SnapshotStore(parent: cacheRoot) }
        else { store = root == "/" ? SnapshotStore() : nil }
        let prior = store?.manifest()
        // The cursor precedes the first read. Changes during this scan are
        // intentionally replayed on the next one, including late file writes.
        var checkpoint: DirectoryCheckpoint?
        var previous: String?
        var changes: [DirectoryChange]?
        let token = UUID().uuidString
        if !forceFull, let store, let prior,
           let saved = try? JSONDecoder().decode(Manifest.self, from: prior),
           saved.matches(plan),
           let replay = DirectoryJournal.replay(since: saved.checkpoint, root: root,
                                                 excluding: [scratch.directory.path, store.directory],
                                                 includeFiles: true,
                                                 onMatchingScope: {
               if control != nil, let hint = saved.preview?.historical(root: root) {
                   sink.yield(.progress(hint))
               }
           }),
           !Task.isCancelled, store.restore(into: scratch.directory, matching: prior) {
            previous = saved.token
            changes = replay.changes
            checkpoint = replay.checkpoint
        } else if store != nil && !Task.isCancelled {
            checkpoint = DirectoryJournal.capture(root: root, scratch: scratch.directory.path)
        }
        try Task.checkCancellation()
        var request = try JSONEncoder().encode(Request(database: scratch.database.path, roots: plan.roots,
                                                        pins: plan.pins, active: plan.active, home: plan.home,
                                                        interactive: control != nil, reducedLoad: reducedLoad,
                                                        generation: token, previous: previous,
                                                        changes: changes, cache: store?.directory))
        request.append(10)
        guard request.count <= 4 * 1024 * 1024 else {
            if previous != nil { throw Restart.full }
            throw InventoryError.request
        }
        let input = Pipe(), output = Pipe()
        // Cancellation or an early worker exit can race with a large request.
        // Suppress SIGPIPE only on this pipe, leaving the host's signal policy untouched.
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0
        else { throw InventoryError.interrupted }
        process.executableURL = tool
        // Only the foreground Mac analysis has a user waiting to navigate.
        // Keep low-power, thermal throttling and unattended work at utility.
        process.qualityOfService = control != nil && !reducedLoad ? .userInitiated : .utility
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.environment = ["TMPDIR": scratch.directory.path]
        try process.run()
        defer {
            control?.disconnect(input.fileHandleForWriting)
            if control != nil { try? input.fileHandleForWriting.close() }
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        try Task.checkCancellation()
        do {
            try input.fileHandleForWriting.write(contentsOf: request)
            if let control {
                try control.connect(input.fileHandleForWriting)
            } else {
                try input.fileHandleForWriting.close()
            }
        } catch {
            try Task.checkCancellation()
            throw InventoryError.interrupted
        }
        var pending = Data()
        var last: ScanPulse?
        var preview: RootPreview?
        let decoder = JSONDecoder()
        while true {
            try Task.checkCancellation()
            let bytes = autoreleasepool { output.fileHandleForReading.availableData }
            if bytes.isEmpty { break }
            pending.append(bytes)
            while let newline = pending.firstIndex(of: 10) {
                let pulse = try decoder.decode(ScanPulse.self, from: pending[..<newline])
                pending.removeSubrange(...newline)
                if pulse.spaceReady == true, preview == nil, store != nil {
                    preview = RootPreview(pulse, root: root)
                }
                if pulse.completed { last = pulse } else { sink.yield(.progress(pulse)) }
            }
            if pending.count > 512 * 1024 { throw InventoryError.invalid }
        }
        process.waitUntilExit()
        try Task.checkCancellation()
        guard process.terminationReason == .exit else { throw InventoryError.interrupted }
        if process.terminationStatus == 2 { throw InventoryError.space }
        guard process.terminationStatus == 0, var last, pending.isEmpty else {
            if previous != nil { throw Restart.full }
            throw InventoryError.invalid
        }
        if last.directories == 0 && last.partial { throw InventoryError.unavailable }
        if last.detailUnavailable == true {
            if previous != nil { throw Restart.full }
            sink.yield(.progress(last))
            return
        }
        let index: FileIndex
        do { index = try FileIndex(scratch, expectedGeneration: startup ? token : nil) }
        catch {
            if previous != nil { throw Restart.full }
            throw error
        }
        try Task.checkCancellation()
        if startup {
            last.persisted = false
            if let store, let checkpoint {
                let next = Manifest(version: 3, token: token, root: root, home: plan.home, pins: plan.pins.sorted(),
                                    active: plan.active.sorted(), checkpoint: checkpoint, preview: preview)
                if let manifest = try? JSONEncoder().encode(next) {
                    last.persisted = store.publish(from: scratch.directory, manifest: manifest, replacing: prior)
                }
            }
        }
        try Task.checkCancellation()
        sink.yield(.ready(last, index))
    }
}

// Pipe reads block until the worker reports progress. Keep that wait off Swift's cooperative pool.
private actor ScanIO {
    private nonisolated let queue = DispatchSerialQueue(label: "org.cleanupview.scanner", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    func consume(_ block: @Sendable () throws -> Void) throws { try block() }
}

/// Keep the private index until the SQLite connection closes.
final class ScanScratch: NSObject, Sendable {
    private let handle: Int32
    let directory: URL
    let database: URL
    init(temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws {
        guard let pointer = realpath(temporaryDirectory.path, nil) else { throw InventoryError.space }
        defer { free(pointer) }
        let temp = URL(fileURLWithPath: String(cString: pointer), isDirectory: true)
        directory = temp.appendingPathComponent("CleanupView-\(UUID())", isDirectory: true)
        database = directory.appendingPathComponent("inventory.sqlite", isDirectory: false)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        handle = open(directory.path, O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard handle >= 0 else {
            _ = rmdir(directory.path)
            throw InventoryError.space
        }
        super.init()
        // On a normal Cmd-Q the process can exit before detached tasks unwind.
        // Remove private index names now, even if SQLite still has them open.
        NotificationCenter.default.addObserver(self, selector: #selector(willTerminate(_:)),
                                                name: NSApplication.willTerminateNotification, object: nil)
    }

    @objc private func willTerminate(_ note: Notification) { discard() }

    func discard() {
        // Resolve only known children relative to the original directory. A
        // path swap must never redirect removal to an unrelated inventory.
        for file in ["inventory.sqlite", "space.sqlite", "inventory.buffer"] {
            for suffix in ["-journal", "-wal", "-shm", ""] {
                _ = unlinkat(handle, file + suffix, 0)
            }
        }
        var held = stat(), current = stat()
        if fstat(handle, &held) == 0, lstat(directory.path, &current) == 0,
           held.st_dev == current.st_dev, held.st_ino == current.st_ino {
            _ = rmdir(directory.path)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        discard()
        _ = close(handle)
    }
}
