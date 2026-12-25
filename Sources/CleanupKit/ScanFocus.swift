import Darwin
import Foundation
import os

/// A scan-scoped, nonblocking control channel. Only opaque, positive directory
/// ids can cross this pipe. No path supplied by the view can extend the scan.
public final class ScanFocus: Sendable {
    private struct State: Sendable {
        var target: Int64 = 1
        var pipe: FileHandle?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public func view(_ id: Int64) {
        guard id > 0 else { return }
        state.withLock {
            $0.target = id
            if let pipe = $0.pipe { Self.send(id, on: pipe) }
        }
    }

    func connect(_ pipe: FileHandle) throws {
        let fd = pipe.fileDescriptor
        let current = fcntl(fd, F_GETFL)
        guard current >= 0, fcntl(fd, F_SETFL, current | O_NONBLOCK) == 0 else {
            throw InventoryError.interrupted
        }
        state.withLock {
            $0.pipe = pipe
            if $0.target != 1 { Self.send($0.target, on: pipe) }
        }
    }

    func disconnect(_ pipe: FileHandle) {
        state.withLock {
            if $0.pipe === pipe { $0.pipe = nil }
        }
    }

    private static func send(_ id: Int64, on pipe: FileHandle) {
        // Shorter than PIPE_BUF. The scanner gives priority to the latest id.
        let line = "\(id)\n"
        _ = line.withCString { Darwin.write(pipe.fileDescriptor, $0, line.utf8.count) }
    }
}

/// Temporary read-only results. They intentionally carry no filesystem
/// identities or selection policies, and cannot become move candidates.
public struct StartupFrame: Sendable, Decodable, Equatable {
    public let id: Int64
    public let path: String
    public let items: [StartupEntry]
    public let more: Bool
    public let largest: [StartupFile]
    public let finished: Bool
    public let partial: Bool
    public let blocked: Bool
    public let historical: Bool?

    public init(id: Int64, path: String, items: [StartupEntry], more: Bool, largest: [StartupFile],
                finished: Bool = false, partial: Bool = false, blocked: Bool = false, historical: Bool? = nil) {
        self.id = id
        self.path = path
        self.items = items
        self.more = more
        self.largest = largest
        self.finished = finished
        self.partial = partial
        self.blocked = blocked
        self.historical = historical
    }
}

public struct StartupEntry: Sendable, Codable, Equatable, Identifiable {
    public let id: Int64
    public let name: String
    public let bytes: Int64
    public let files: Int
    public let folder: Bool
    public let partial: Bool
    public let finished: Bool
    public let blocked: Bool

    public init(id: Int64, name: String, bytes: Int64, files: Int, folder: Bool, partial: Bool,
                finished: Bool, blocked: Bool) {
        self.id = id
        self.name = name
        self.bytes = bytes
        self.files = files
        self.folder = folder
        self.partial = partial
        self.finished = finished
        self.blocked = blocked
    }
}

public struct StartupFile: Sendable, Decodable, Equatable {
    public let path: String
    public let bytes: Int64

    public init(path: String, bytes: Int64) {
        self.path = path
        self.bytes = bytes
    }
}
