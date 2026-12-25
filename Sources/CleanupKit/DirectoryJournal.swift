import CoreServices
import Darwin
import Foundation

/// A device journal cursor is valid only for the same volume, hierarchy and reader.
/// Capture it *before* scanning. Publish it only with the resulting complete indexes.
struct DirectoryCheckpoint: Codable, Equatable, Sendable {
    fileprivate let scope: JournalScope
    fileprivate let cursor: FSEventStreamEventId

    func matches(root: String) -> Bool { JournalScope(root: root) == scope }
}

/// A shallow change means enumerate this directory's immediate entries and
/// reconcile new, replaced or missing children. Recursive changes include descendants.
struct DirectoryChange: Codable, Equatable, Sendable {
    let path: String
    let recursive: Bool
    // Present only if every event for this directory names a regular file.
    // The worker still verifies directory membership before reusing any data.
    var files: [String]? = nil
}

enum DirectoryJournal {
    static func capture(root: String, scratch: String? = nil) -> DirectoryCheckpoint? {
        read(root: root, prior: nil, excluding: scratch.map { [$0] } ?? [])?.checkpoint
    }

    static func changes(since prior: DirectoryCheckpoint, root: String, excluding: [String]) -> [DirectoryChange]? {
        replay(since: prior, root: root, excluding: excluding)?.changes
    }

    /// Use one barrier both to finish replay and to obtain the next checkpoint.
    /// A caller supplies its private scan scratch directory first. No watcher
    /// survives this synchronous call on the scanner's background queue.
    static func replay(since prior: DirectoryCheckpoint, root: String, excluding: [String], includeFiles: Bool = false,
                       onMatchingScope: () -> Void = {})
        -> (checkpoint: DirectoryCheckpoint, changes: [DirectoryChange])? {
        read(root: root, prior: prior, excluding: excluding, includeFiles: includeFiles, onMatchingScope: onMatchingScope)
    }

    private static func read(root: String, prior: DirectoryCheckpoint?, excluding: [String], includeFiles: Bool = false,
                             onMatchingScope: () -> Void = {})
        -> (checkpoint: DirectoryCheckpoint, changes: [DirectoryChange])? {
        guard !Task.isCancelled, let scope = JournalScope(root: root),
              prior == nil || prior?.scope == scope,
              let barrier = JournalBarrier(directory: excluding.first, device: scope.data.device)
        else { return nil }
        let since = prior?.cursor ?? FSEventStreamEventId(kFSEventStreamEventIdSinceNow)
        guard since != 0, prior == nil || since != UInt64.max else { return nil }

        // Only a read-only historical hint may use this early signal.
        // The checkpoint still requires a complete, verified replay.
        if prior != nil { onMatchingScope() }

        // Device-relative streams accept one path. Real startup scans watch
        // the Data volume. For fixtures, filter to the common enclosing tree.
        let base = prior == nil ? barrier.directory : commonAncestor(root, barrier.directory)
        let paths = [String(base.dropFirst())] as CFArray
        let sink = JournalReceiver(root: root, excluding: excluding, marker: barrier.path, replay: prior != nil)
        defer { withExtendedLifetime(sink) {} }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(sink).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreateRelativeToDevice(nil, { _, ctx, count, paths, flags, ids in
            guard let ctx else { return }
            let target = Unmanaged<JournalReceiver>.fromOpaque(ctx).takeUnretainedValue()
            target.receive(count: count, paths: paths, flags: flags, ids: ids)
        }, &context, scope.data.device, paths, since, 0.005, flags) else { return nil }

        let queue = DispatchQueue(label: "org.cleanupview.directory-events", qos: .utility)
        FSEventStreamSetDispatchQueue(stream, queue)
        let started = FSEventStreamStart(stream)
        let reached = started && barrier.create() && sink.waitForBoundary()
        if started {
            if reached && queue.sync(execute: { sink.complete }) {
                FSEventStreamFlushSync(stream)
            }
            FSEventStreamStop(stream)
        }
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        queue.sync {} // Drain callback work while its context is still retained.
        guard reached, sink.complete, !Task.isCancelled, DispatchTime.now() <= sink.deadline,
              sink.cursor > (prior?.cursor ?? 0), sink.cursor < UInt64.max,
              JournalScope(root: root) == scope, let changes = sink.events.changes(includeFiles: includeFiles) else { return nil }
        return (DirectoryCheckpoint(scope: scope, cursor: sink.cursor), changes)
    }

    private static func commonAncestor(_ root: String, _ other: String) -> String {
        var base = root
        while base != "/" && base != other && !other.hasPrefix(base + "/") {
            base = DirectoryEvents.parent(base)
        }
        return base
    }
}

private struct JournalScope: Codable, Equatable, Sendable {
    struct Stamp: Codable, Equatable, Sendable {
        let device: dev_t
        let volume: Int32
        let inode: ino_t
        let owner: uid_t
        let group: gid_t
        let mode: mode_t
        let readOnly: Bool

        init?(_ path: String) {
            let fd = open(path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY | O_NONBLOCK)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var info = stat(), fs = statfs()
            guard fstat(fd, &info) == 0, fstatfs(fd, &fs) == 0,
                  fs.f_flags & UInt32(MNT_LOCAL) != 0, faccessat(fd, ".", R_OK | X_OK, 0) == 0 else { return nil }
            device = info.st_dev
            volume = fs.f_fsid.val.0
            inode = info.st_ino
            owner = info.st_uid
            group = info.st_gid
            mode = info.st_mode
            readOnly = fs.f_flags & UInt32(MNT_RDONLY) != 0
        }
    }

    let user: uid_t
    let group: gid_t
    let groups: [gid_t]
    let bundle: String?
    let path: String
    let system: Stamp
    let data: Stamp
    let journal: String
    let os: String

    init?(root: String) {
        guard root.first == "/", !root.utf8.contains(0), root == "/" || !root.hasSuffix("/"),
              let system = Stamp(root), let data = Stamp(root == "/" ? "/System/Volumes/Data" : root),
              !data.readOnly, data.device == system.device || system.readOnly,
              let groups = Self.currentGroups(),
              let uuid = FSEventsCopyUUIDForDevice(data.device) else { return nil }
        path = root
        user = geteuid()
        group = getegid()
        self.groups = groups
        bundle = Bundle.main.bundleIdentifier
        self.system = system
        self.data = data
        journal = CFUUIDCreateString(nil, uuid) as String
        os = ProcessInfo.processInfo.operatingSystemVersionString
    }

    private static func currentGroups() -> [gid_t]? {
        let count = getgroups(0, nil)
        guard count >= 0 else { return nil }
        var groups = [gid_t](repeating: 0, count: Int(count))
        guard getgroups(count, &groups) == count else { return nil }
        return groups.sorted()
    }
}

// FlushSync alone only drains what the daemon already knows. Waiting for
// our own newly created file first gives a same-device event boundary, even
// for an immediate second scan. Use only private temporary storage.
private final class JournalBarrier {
    let directory: String
    let name = ".cleanupview-event-" + UUID().uuidString
    var path: String { directory + "/" + name }
    private let parent: Int32
    private var file: Int32 = -1

    init?(directory: String?, device: dev_t) {
        let path: String
        if let directory {
            path = directory
        } else {
            guard let resolved = realpath(FileManager.default.temporaryDirectory.path, nil) else { return nil }
            defer { free(resolved) }
            path = String(cString: resolved)
        }
        guard path.first == "/", !path.utf8.contains(0), !path.hasSuffix("/") else { return nil }
        let fd = open(path, O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_RDONLY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_dev == device,
              info.st_mode & 0o077 == 0 else {
            close(fd)
            return nil
        }
        parent = fd
        self.directory = DirectoryEvents.logicalPath(path)
    }

    func create() -> Bool {
        file = openat(parent, name, O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_WRONLY | O_CLOEXEC, 0o600)
        return file >= 0
    }

    deinit {
        if file >= 0 {
            var held = stat(), current = stat()
            if fstat(file, &held) == 0, fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
               held.st_dev == current.st_dev, held.st_ino == current.st_ino {
                _ = unlinkat(parent, name, 0)
            }
            close(file)
        }
        close(parent)
    }
}

/// Reduces file events to directory work before anything crosses the pipe.
/// Unknown or incomplete history always requests a new full traversal.
struct DirectoryEvents {
    private static let invalidate = UInt32(kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped |
        kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagRootChanged |
        kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)
    private static let structure = UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved |
        kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemCloned)
    private static let permissions = UInt32(kFSEventStreamEventFlagItemInodeMetaMod |
        kFSEventStreamEventFlagItemChangeOwner | kFSEventStreamEventFlagItemXattrMod)
    private static let ordinaryFile = UInt32(kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemIsSymlink |
        kFSEventStreamEventFlagItemIsHardlink | kFSEventStreamEventFlagItemIsLastHardlink)
    private let root: String
    private let excluded: [String]
    private let scratchParent: String?
    private var touched = [String: Bool]()
    private var leaves = [String: Set<String>]()
    private var leafBytes = 0
    private var bytes = 0
    private(set) var invalid = false
    private(set) var historyDone = false

    init(root: String, excluding: [String]) {
        self.root = root
        excluded = excluding.map(Self.logicalPath)
        if let scratch = excluded.first, Self.isScratch(scratch.split(separator: "/").last) {
            scratchParent = Self.parent(scratch)
        } else {
            scratchParent = nil
        }
    }

    static func logicalPath(_ event: String) -> String {
        var path = event.first == "/" ? event : "/" + event
        if path != "/" && path.utf8.last == 47 { path.removeLast() }
        let data = "/System/Volumes/Data"
        if path == data { return "/" }
        if path.hasPrefix(data + "/") { path.removeFirst(data.count) }
        return path
    }

    static func parent(_ path: String) -> String {
        guard let slash = path.utf8.lastIndex(of: 47), slash != path.startIndex else { return "/" }
        return String(path[..<slash])
    }

    private static func isScratch(_ component: Substring?) -> Bool {
        guard let component, component.hasPrefix("CleanupView-") else { return false }
        return UUID(uuidString: String(component.dropFirst("CleanupView-".count))) != nil
    }

    mutating func consume(path: String?, flags: UInt32, id: UInt64, captureOnly: Bool = false) {
        guard !invalid else { return }
        if flags & Self.invalidate != 0 { invalid = true; return }
        if flags & UInt32(kFSEventStreamEventFlagHistoryDone) != 0 { historyDone = true; return }
        // A newly created scan root may still have pending notifications.
        // Capture precedes a full read, so it needs only the marker and
        // stream integrity. We verify the root identity again after stopping.
        if captureOnly { return }
        guard let raw = path, id > 0, id < UInt64.max, !raw.utf8.contains(0),
              raw.withCString({ strstr($0, "//") == nil }) else { invalid = true; return }
        let path = Self.logicalPath(raw)
        guard root == "/" || path == root || path.hasPrefix(root + "/") else { return }
        // Compare ASCII separators literally, including for decomposed file names.
        if path.withCString({ strstr($0, "/../") != nil || strstr($0, "/./") != nil }) ||
            path.hasSuffix("/..") || path.hasSuffix("/.") { invalid = true; return }
        if excluded.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return }
        if let parent = scratchParent, path.hasPrefix(parent + "/"),
           Self.isScratch(path.dropFirst(parent.count + 1).split(separator: "/", maxSplits: 1).first) {
            // Old temporary workspaces may already be gone. Check only the
            // parent for membership, never recurse through the entire temp tree.
            add(parent, recursive: false)
            return
        }

        let mustScan = flags & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0
        let directory = flags & UInt32(kFSEventStreamEventFlagItemIsDir) != 0
        let file = flags & Self.ordinaryFile != 0 && !directory
        let structural = flags & Self.structure != 0
        let access = flags & Self.permissions != 0
        // Routine rollback journal traffic does not imply a privilege change.
        // A database or WAL write, or replacement of the TCC directory, can
        // invalidate the visibility of unrelated directories across the disk.
        if path.hasSuffix("/Library/Application Support/com.apple.TCC/TCC.db") ||
            path.hasSuffix("/Library/Application Support/com.apple.TCC/TCC.db-wal") ||
            ((structural || access || mustScan) && path.hasSuffix("/Library/Application Support/com.apple.TCC")) {
            invalid = true
            return
        }
        if path == root {
            if mustScan || structural || access { invalid = true }
            else { add(root, recursive: false) }
        } else if file && !mustScan {
            let regular = flags & Self.ordinaryFile == UInt32(kFSEventStreamEventFlagItemIsFile)
            let name = regular ? path.utf8.lastIndex(of: 47).map {
                String(decoding: path.utf8[path.utf8.index(after: $0)...], as: UTF8.self)
            } : nil
            add(Self.parent(path), recursive: false, file: name)
        } else {
            if structural || access || !directory { add(Self.parent(path), recursive: false) }
            add(path, recursive: mustScan || structural || access)
        }
    }

    private mutating func add(_ path: String, recursive: Bool, file: String? = nil) {
        // A broad event always wins, irrespective of arrival order. Dropping
        // a hint only changes the cost of a refresh, never its coverage.
        if let file, !file.isEmpty, !recursive, leafBytes < 512 * 1024,
           touched[path] == nil || leaves[path] != nil,
           (leaves[path]?.count ?? 0) < 2_048 {
            if leaves[path, default: []].insert(file).inserted { leafBytes += file.utf8.count + 16 }
        } else {
            leaves[path] = nil
        }
        if let old = touched[path] {
            if !old && recursive { touched[path] = true }
            return
        }
        bytes += path.utf8.count
        guard touched.count < 16_384, bytes <= 4 * 1024 * 1024 else { invalid = true; return }
        touched[path] = recursive
    }

    var result: [DirectoryChange]? { changes(includeFiles: false) }

    func changes(includeFiles: Bool) -> [DirectoryChange]? {
        guard !invalid else { return nil }
        // Trailing slashes keep descendants adjacent despite names such as
        // /Users/Test, /Users/Test-near and /Users/Test/Child.
        let sorted = touched.map { (path: $0.key, prefix: $0.key == "/" ? "/" : $0.key + "/", recursive: $0.value) }
            .sorted { $0.prefix.utf8.lexicographicallyPrecedes($1.prefix.utf8) }
        var result = [DirectoryChange]()
        var subtree: String?
        var length = 0
        for row in sorted {
            if let subtree, row.path.hasPrefix(subtree) { continue }
            subtree = row.recursive ? row.prefix : nil
            length += row.path.utf8.count + 48
            guard length <= 1_500_000 else { return nil }
            let files = includeFiles && !row.recursive ? leaves[row.path]?.sorted() : nil
            result.append(DirectoryChange(path: row.path, recursive: row.recursive, files: files))
        }
        return result
    }
}

private final class JournalReceiver {
    private let ready = DispatchSemaphore(value: 0)
    let deadline: DispatchTime
    private let replay: Bool
    private let marker: String
    private var budget = 250_000
    private(set) var events: DirectoryEvents
    private(set) var cursor: UInt64 = 0
    var complete: Bool { !events.invalid && cursor != 0 && (!replay || events.historyDone) }

    init(root: String, excluding: [String], marker: String, replay: Bool) {
        // Heavy builds can generate tens of thousands of events. Allow for
        // multiple daemon batches while still bounding the cost of stale history.
        deadline = .now() + .milliseconds(replay ? 5_000 : 1_500)
        events = DirectoryEvents(root: root, excluding: excluding)
        self.replay = replay
        self.marker = marker
    }

    func waitForBoundary() -> Bool {
        while !Task.isCancelled && DispatchTime.now() < deadline {
            if ready.wait(timeout: min(deadline, .now() + .milliseconds(100))) == .success { return true }
        }
        return false
    }

    func receive(count: Int, paths: UnsafeMutableRawPointer, flags: UnsafePointer<UInt32>, ids: UnsafePointer<UInt64>) {
        guard !events.invalid else { return }
        let names = paths.assumingMemoryBound(to: UnsafePointer<CChar>?.self)
        for i in 0..<count {
            if budget <= 0 || (i % 128 == 0 && DispatchTime.now() > deadline) {
                events.consume(path: nil, flags: 0, id: 0)
                break
            }
            budget -= 1
            let path = names[i].flatMap { String(validatingCString: $0) }
            if let path, flags[i] & UInt32(kFSEventStreamEventFlagItemCreated) != 0,
               DirectoryEvents.logicalPath(path) == marker { cursor = ids[i] }
            events.consume(path: path, flags: flags[i], id: ids[i], captureOnly: !replay)
            if events.invalid { break }
        }
        if complete || events.invalid { ready.signal() }
    }
}
