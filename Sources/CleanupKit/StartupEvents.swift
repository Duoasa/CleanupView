import CoreServices
import Darwin
import Foundation

/// Replay one device's historical events, then detach. No watcher runs while
/// CleanupView is closed, and no per-file path leaves the callback.
struct StartupEvents: Sendable {
    struct Query: Sendable {
        let device: dev_t
        let since: UInt64
        let root: String
        let excluded: String
        let saving: Bool
    }

    let identity: @Sendable (dev_t) -> String?
    let current: @Sendable (dev_t, Date) -> UInt64
    let changes: @Sendable (Query) -> Set<String>?

    static let system = StartupEvents(
        identity: { device in
            guard let uuid = FSEventsCopyUUIDForDevice(device) else { return nil }
            return CFUUIDCreateString(nil, uuid) as String
        },
        // Resume in the same device's event namespace, even across boots.
        // This API takes a Unix timestamp. It may conservatively return an
        // older boundary, in which case replay will invalidate extra rows.
        current: { device, date in
            FSEventsGetLastEventIdForDeviceBeforeTime(device, date.timeIntervalSince1970)
        },
        changes: { replay($0) }
    )

    /// Called from the cache actor's private queue, never from the event queue.
    private static func replay(_ query: Query) -> Set<String>? {
        let sink = EventSink(query: query)
        // The sink outlives the stream and its final callback. Avoid a closure
        // isolated to the caller's actor in this C callback.
        defer { withExtendedLifetime(sink) {} }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(sink).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let paths = [String(query.root.dropFirst())] as CFArray
        let options = FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreateRelativeToDevice(nil, { _, context, count, paths, flags, ids in
            guard let context else { return }
            let sink = Unmanaged<EventSink>.fromOpaque(context).takeUnretainedValue()
            sink.receive(count, paths, flags, ids)
        }, &context, query.device, paths, query.since, 0.01, options) else { return nil }

        let queue = DispatchQueue(label: "org.cleanupview.event-history", qos: .userInitiated)
        FSEventStreamSetDispatchQueue(stream, queue)
        let started = FSEventStreamStart(stream)
        let signaled = started && sink.finished.wait(timeout: sink.deadline) == .success
        if started {
            if signaled && queue.sync(execute: { sink.result.complete && !sink.result.invalid }) {
                FSEventStreamFlushSync(stream)
            }
            FSEventStreamStop(stream)
        }
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        queue.sync {} // Drain previously submitted callbacks before releasing the context.
        guard signaled, DispatchTime.now() <= sink.deadline else { return nil }
        return sink.result.changedBranches
    }
}

/// Reduce event paths to a fixed set of directory names. A dropped event or
/// an inaccessible log makes the entire preview unusable, not just one row.
struct StartupChanges {
    private static let invalidating = FSEventStreamEventFlags(
        kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped |
        kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagRootChanged |
        kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount
    )

    private static let slash: UInt8 = 0x2f
    private static let projection = Array("System/Volumes/Data/".utf8)
    private static let names = Dictionary(uniqueKeysWithValues: StartupCache.allowed.map {
        ($0.dropFirst().lowercased(), $0)
    })
    private let root: [UInt8]
    private let excluded: [UInt8]
    private(set) var complete = false
    private(set) var invalid = false
    private var dirty = Set<String>()
    var changedBranches: Set<String>? { complete && !invalid ? dirty : nil }

    init(_ query: StartupEvents.Query) {
        root = Array(query.root.utf8.dropFirst())
        excluded = Array(query.excluded.utf8.dropFirst())
    }

    mutating func consume(path: UnsafePointer<CChar>?, flags: FSEventStreamEventFlags, id: UInt64) {
        guard !invalid else { return }
        if flags & Self.invalidating != 0 { invalid = true; return }
        if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone) != 0 {
            complete = true
            return
        }
        guard id != 0, id != UInt64.max, let path, strstr(path, "/com.apple.TCC") == nil else {
            invalid = true
            return
        }
        // Read only the leading component of these system-provided C strings.
        // A busy volume may return thousands of long paths in one callback.
        var bytes = UnsafeRawBufferPointer(start: path, count: strlen(path))[...]
        if bytes.first == Self.slash { bytes = bytes.dropFirst() }
        if bytes.starts(with: Self.projection) {
            bytes = bytes.dropFirst(Self.projection.count)
        } else if bytes.elementsEqual(Self.projection.dropLast()) {
            invalid = true
            return
        }
        if !excluded.isEmpty && bytes.starts(with: excluded) &&
            (bytes.count == excluded.count || bytes.dropFirst(excluded.count).first == Self.slash) { return }
        if !root.isEmpty {
            guard bytes.starts(with: root), bytes.dropFirst(root.count).first == Self.slash else {
                invalid = true
                return
            }
            bytes = bytes.dropFirst(root.count + 1)
        }
        let top = bytes.prefix(while: { $0 != Self.slash })
        guard !top.isEmpty, top.first != 0 else { invalid = true; return }
        let name = String(decoding: top, as: UTF8.self).lowercased()
        if name == "." || name == ".." { invalid = true; return }
        if let branch = Self.names[name] { dirty.insert(branch) }
    }
}

private final class EventSink {
    let finished = DispatchSemaphore(value: 0)
    let deadline: DispatchTime
    private var remaining = 100_000
    var result: StartupChanges
    init(query: StartupEvents.Query) {
        result = StartupChanges(query)
        // Saving can catch up in the background. Preview must yield quickly
        // to the live view even if the history is unusually busy or old.
        deadline = .now() + .milliseconds(query.saving ? 1_500 : 350)
    }

    // Only the stream's serial callback queue writes the accumulator.
    func receive(_ count: Int, _ paths: UnsafeMutableRawPointer,
                 _ flags: UnsafePointer<FSEventStreamEventFlags>, _ ids: UnsafePointer<FSEventStreamEventId>) {
        guard !result.invalid else { return }
        let names = paths.assumingMemoryBound(to: UnsafePointer<CChar>?.self)
        for i in 0..<count {
            if remaining <= 0 || (i % 256 == 0 && DispatchTime.now() > deadline) {
                result.consume(path: nil, flags: 0, id: 0)
                break
            }
            remaining -= 1
            result.consume(path: names[i], flags: flags[i], id: ids[i])
            if result.invalid { break }
        }
        if result.complete || result.invalid { finished.signal() }
    }
}
