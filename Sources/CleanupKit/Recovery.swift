import Darwin
import Dispatch
import Foundation

/// A scanner's snapshot. Moving a path always requires a fresh identity check.
public struct MoveCandidate: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable, Codable {
        case file, application, appCache
    }

    public let url: URL
    public let device: UInt64
    public let inode: UInt64
    public let changedSeconds: Int64
    public let changedNanos: Int64
    public let allocatedBytes: Int64
    public let kind: Kind

    public init(url: URL, device: UInt64, inode: UInt64, changedSeconds: Int64, changedNanos: Int64,
                allocatedBytes: Int64, kind: Kind) {
        self.url = url
        self.device = device
        self.inode = inode
        self.changedSeconds = changedSeconds
        self.changedNanos = changedNanos
        self.allocatedBytes = allocatedBytes
        self.kind = kind
    }
}

public struct MoveSummary: Sendable {
    public private(set) var moved = 0
    public private(set) var skipped = 0
    public private(set) var uncertain = 0
    public private(set) var bytes: Int64 = 0
    public private(set) var cancelled = false
    private let restoring: Bool

    public var message: String {
        var parts = [String]()
        if cancelled { parts.append("已停止") }
        if moved > 0 { parts.append(restoring ? "已恢复 \(moved) 项" : "已将 \(moved) 项移到废纸篓") }
        if skipped > 0 { parts.append("跳过 \(skipped) 项") }
        if uncertain > 0 { parts.append("\(uncertain) 项需在访达中核对") }
        return parts.isEmpty ? "没有需要处理的项目。" : parts.joined(separator: "，") + "。"
    }

    init(restoring: Bool = false) { self.restoring = restoring }

    mutating func stop() { cancelled = true }

    mutating func count(_ status: RecoveryEntry.Status, _ amount: Int64) {
        switch status {
        case .moved where !restoring, .restored where restoring:
            moved += 1
            bytes += min(max(amount, 0), Int64.max - bytes)
        case .uncertain:
            uncertain += 1
        default:
            skipped += 1
        }
    }
}

public struct RecoveryBatch: Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let date: Date
    public let total: Int
    public let moved: Int
    public let skipped: Int
    public let restored: Int
    public let uncertain: Int
}

public struct RecoveryEntry: Identifiable, Sendable {
    public enum Status: Int, Sendable {
        case uncertain, moved, skipped, restored
    }

    public let id: Int64
    public let original: URL
    public let bytes: Int64
    public let status: Status
    public let note: String
}

/// The sole writer of the private recovery database. A short committed intent
/// precedes each block of Finder operations. Interrupted moves stay uncertain
/// unless both the move and the destination proof have been recorded.
public actor RecoveryStore {
    // Finder operations and synchronous journal commits run away from the
    // main actor and the cooperative executor used by the scanner's clients.
    private nonisolated let queue = DispatchSerialQueue(label: "org.cleanupview.recovery", qos: .utility)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let historyFolder: URL
    private let home: URL
    private let testTrash: URL?
    private let trash: @Sendable (URL) throws -> URL?
    private static let blockSize = 32

    public init() {
        historyFolder = URL.applicationSupportDirectory
            .appending(path: "CleanupView/Recovery", directoryHint: .isDirectory)
        home = FileManager.default.homeDirectoryForCurrentUser
        testTrash = nil
        trash = { url in
            var location: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &location)
            return location as URL?
        }
    }

    /// Tests must supply all storage and an isolated mover. There is no fallback
    /// to the system Trash or to the user's Application Support directory.
    init(history: URL, home: URL, trashDirectory: URL, trash: @escaping @Sendable (URL) throws -> URL?) {
        self.historyFolder = history
        self.home = home
        self.testTrash = trashDirectory
        self.trash = trash
    }

    public func move(
        _ items: [MoveCandidate], title: String, protectedPaths: [String],
        validate: (@Sendable (MoveCandidate) throws -> Void)? = nil,
        batchID: UUID = UUID(),
        progress: @Sendable (Int) -> Void = { _ in }
    ) throws -> MoveSummary {
        var summary = MoveSummary()
        guard !items.isEmpty else { return summary }
        try Task.checkCancellation()
        let policy = try RecoveryPolicy(home: home, history: historyFolder, trash: testTrash, protected: protectedPaths)
        let database = try RecoveryJournal(folder: historyFolder)
        var handles = RecoveryHandles()
        // Slow package validation gets a dedicated receipt before the next
        // package is examined. Group file writes to amortize SQLite syncs.
        let chunk = items.allSatisfy { $0.kind == .file } ? Self.blockSize : 1
        for start in stride(from: 0, to: items.count, by: chunk) {
            if Task.isCancelled { summary.stop(); break }
            let block = items[start..<min(start + chunk, items.count)]
            let rows = try database.plan(block, batch: batchID, title: title)
            var results = [RecoveryResult]()
            for (index, row) in rows.enumerated() {
                let item = block[start + index]
                let result: RecoveryResult = autoreleasepool {
                    do {
                        try Task.checkCancellation()
                        try policy.checkPath(item.url, kind: item.kind)
                        guard item.kind == .file || validate != nil else { throw RecoveryIssue.protected }
                        try validate?(item)
                        let ticket = try policy.match(item, handles: &handles, bulk: items.count > 4)
                        try Task.checkCancellation()
                        let destination: URL?
                        do {
                            destination = try trash(item.url)
                        } catch {
                            if !policy.atOriginalLocation(ticket) {
                                return .init(id: row, status: .uncertain, note: RecoveryIssue.receipt.localizedDescription)
                            }
                            throw error
                        }
                        guard let destination,
                              let receipt = try? policy.receipt(for: ticket, destination: destination)
                        else {
                            return .init(id: row, status: .uncertain, note: RecoveryIssue.receipt.localizedDescription)
                        }
                        return .init(id: row, status: .moved, receipt: receipt)
                    } catch is CancellationError {
                        return .init(id: row, status: .skipped, note: "已取消。")
                    } catch {
                        return .init(id: row, status: .skipped,
                                     note: (error as? LocalizedError)?.errorDescription ?? "移到废纸篓失败，请检查权限。")
                    }
                }
                results.append(result)
                summary.count(result.status, item.allocatedBytes)
                if Task.isCancelled { summary.stop() } else { progress(start + index + 1) }
            }
            try database.finish(results)
        }
        return summary
    }

    private func hasHistory() throws -> Bool {
        let fd = open(historyFolder.path, O_NOFOLLOW_ANY | O_DIRECTORY | O_RDONLY | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return false }
            throw RecoveryIssue.journal
        }
        close(fd)
        return true
    }

    public func history(offset: Int = 0, limit: Int = 20) throws -> [RecoveryBatch] {
        guard try hasHistory() else { return [] }
        return try RecoveryJournal(folder: historyFolder).batches(offset: offset, limit: limit)
    }

    public func entries(in batch: UUID, offset: Int = 0, limit: Int = 50) throws -> [RecoveryEntry] {
        guard try hasHistory() else { return [] }
        return try RecoveryJournal(folder: historyFolder).entries(batch, offset: offset, limit: limit)
    }

    public func restore(_ batch: UUID, itemID: Int64? = nil,
                        progress: @Sendable (Int) -> Void = { _ in }) throws -> MoveSummary {
        var summary = MoveSummary(restoring: true)
        guard try hasHistory() else { return summary }
        let policy = try RecoveryPolicy(home: home, history: historyFolder, trash: testTrash, protected: [])
        let database = try RecoveryJournal(folder: historyFolder)
        var after: Int64 = 0
        while true {
            if Task.isCancelled { summary.stop(); break }
            let pending = try database.pending(batch, itemID: itemID, after: after, limit: Self.blockSize)
            guard !pending.isEmpty else { break }
            var results = [RecoveryResult]()
            for (entry, receipt) in pending {
                if Task.isCancelled { summary.stop(); break }
                after = entry.id
                let result: RecoveryResult = autoreleasepool {
                    do {
                        try policy.restore(receipt, to: entry.original)
                        return .init(id: entry.id, status: .restored)
                    } catch let issue as RecoveryIssue {
                        return .init(id: entry.id, status: issue == .receipt ? .uncertain : .moved,
                                     note: issue.localizedDescription, receipt: receipt)
                    } catch {
                        return .init(id: entry.id, status: .moved, note: "恢复失败，请检查权限。", receipt: receipt)
                    }
                }
                results.append(result)
                summary.count(result.status, entry.bytes)
                progress(summary.moved + summary.skipped + summary.uncertain)
            }
            try database.finish(results)
            if itemID != nil { break }
        }
        return summary
    }
}

struct RecoveryResult {
    let id: Int64
    let status: RecoveryEntry.Status
    var note: String = ""
    var receipt: RecoveryReceipt? = nil
}

enum RecoveryIssue: String, LocalizedError {
    case journal = "无法读写操作记录，请检查权限和磁盘空间。"
    case inUse = "另一项操作正在使用恢复记录，请稍后重试。"
    case protected = "此位置或文件类型受保护。"
    case changed = "项目已更改或不可访问，请重新扫描。"
    case busy = "项目正在使用，请先退出相关应用。"
    case inspection = "无法核实项目的使用状态。"
    case receipt = "无法核实废纸篓中的项目，请在访达中核对。"
    case parent = "原文件夹已更改或无法访问。"
    case conflict = "原位置已有同名项目，未覆盖。"
    case restore = "无法恢复，请检查原位置的权限。"
    var errorDescription: String? { rawValue }
}
