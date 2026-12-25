import CoreServices
import Darwin
import Foundation

/// A historical size hint. No paths supplied by a cache may authorize an operation.
public struct StartupSummary: Sendable, Codable, Equatable {
    public let path: String
    public let allocated: Int64
    public let files: Int
    public let partial: Bool

    public init(path: String, allocated: Int64, files: Int, partial: Bool) {
        self.path = path
        self.allocated = allocated
        self.files = files
        self.partial = partial
    }
}

/// Small, read-only previews for the startup disk. Reopening never trusts a
/// historical inventory or omits any part of the new metadata traversal.
public actor StartupCache {
    private nonisolated let queue = DispatchSerialQueue(label: "org.cleanupview.preview", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    static let allowed: Set<String> = [
        "/Users", "/Applications", "/Library", "/System", "/opt", "/private", "/usr", "/bin", "/sbin",
        "/cores", "/pkg", "/AppleInternal"
    ]
    private static let lifetime: TimeInterval = 6 * 60 * 60
    private let root: String
    private let storage: SummaryStorage?
    private let events: StartupEvents
    private let now: @Sendable () -> Date
    private var baseline: Baseline?

    public init() {
        root = "/"
        storage = SummaryStorage.system
        events = .system
        now = { Date() }
    }

    init(root: URL, cacheRoot: URL, events: StartupEvents = .system, now: @escaping @Sendable () -> Date = { Date() }) {
        self.root = root.path
        storage = SummaryStorage(parent: cacheRoot.path)
        self.events = events
        self.now = now
    }

    /// Capture the event cursor BEFORE traversing. Changes during scanning
    /// must invalidate the corresponding branches on the next launch too.
    public func begin() {
        baseline = capture()
    }

    public func load() -> [StartupSummary] {
        guard let storage, !Task.isCancelled, let data = storage.read() else { return [] }
        guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data), snapshot.version == 1,
              validAge(snapshot.started), let current = capture(), current.scope == snapshot.scope,
              snapshot.cursor > 0, snapshot.cursor <= current.cursor, !snapshot.rows.isEmpty,
              snapshot.rows.count <= Self.allowed.count,
              Set(snapshot.rows.map(\.summary.path)).count == snapshot.rows.count,
              snapshot.rows.allSatisfy({ valid($0.summary) }),
              let dirty = changed(since: snapshot.cursor, current: current, saving: false) else {
            if !Task.isCancelled { storage.remove(matching: data) }
            return []
        }
        guard !Task.isCancelled else { return [] }
        return snapshot.rows.compactMap { row in
            let name = row.summary.path
            guard !dirty.contains(name), row.stamp == current.branches[name] else { return nil }
            return row.summary
        }
    }

    /// Commit only finished runs. Preserve the partial flag for any directories
    /// where the scanner could measure only a lower bound.
    public func store(_ entries: [StartupSummary]) {
        defer { baseline = nil }
        guard let baseline, let storage, !Task.isCancelled else { return }
        let prior = storage.read()
        guard validAge(baseline.started), let current = capture(), baseline.scope == current.scope,
              current.cursor >= baseline.cursor,
              let dirty = changed(since: baseline.cursor, current: current, saving: true) else {
            if let prior, !Task.isCancelled { storage.remove(matching: prior) }
            return
        }
        // Advance the cursor only after checking the full traversal interval.
        // This keeps reopen independent of the cost of replaying that history.
        var seen = Set<String>()
        let rows = entries.compactMap { item -> Row? in
            guard valid(item), !dirty.contains(item.path), let stamp = baseline.branches[item.path],
                  stamp == current.branches[item.path], seen.insert(item.path).inserted else { return nil }
            return Row(summary: item, stamp: stamp)
        }
        guard !Task.isCancelled else { return }
        guard !rows.isEmpty else {
            if let prior { storage.remove(matching: prior) }
            return
        }
        let result = Snapshot(version: 1, started: baseline.started, scope: baseline.scope,
                              cursor: current.cursor, rows: rows)
        if let data = try? JSONEncoder().encode(result) { storage.save(data, replacing: prior) }
    }

    public func clear() {
        baseline = nil
        storage?.remove()
    }

    private func changed(since cursor: UInt64, current: Baseline, saving: Bool) -> Set<String>? {
        guard let storage, !Task.isCancelled else { return nil }
        let query = StartupEvents.Query(device: current.scope.data.device, since: cursor,
                                        root: root, excluded: storage.directory, saving: saving)
        // The log and permissions can change while the daemon catches up.
        // Compare only the fixed directory set. Keep the pre-replay cursor
        // so no events received after the history barrier can be skipped.
        guard var dirty = events.changes(query), let after = capture(),
              after.cursor >= current.cursor, after.scope == current.scope else { return nil }
        for name in Self.allowed where after.branches[name] != current.branches[name] {
            dirty.insert(name)
        }
        return dirty
    }

    private func valid(_ row: StartupSummary) -> Bool {
        Self.allowed.contains(row.path) && row.allocated >= 0 && row.files >= 0 &&
        row.allocated <= Int64.max / Int64(Self.allowed.count) && row.files <= Int.max / Self.allowed.count
    }

    private func validAge(_ date: Date) -> Bool {
        let age = now().timeIntervalSince(date)
        return age >= 0 && age < Self.lifetime
    }

    private struct Baseline {
        let started: Date
        let cursor: UInt64
        let scope: Scope
        let branches: [String: Stamp]
    }
    private struct Snapshot: Codable {
        let version: Int
        let started: Date
        let scope: Scope
        let cursor: UInt64
        let rows: [Row]
    }
    private struct Row: Codable {
        let summary: StartupSummary
        let stamp: Stamp
    }
    private struct Scope: Codable, Equatable {
        let user: uid_t
        let group: gid_t
        let root: Stamp
        let data: Stamp
        let journal: String
        let system: String
    }

    private func capture() -> Baseline? {
        guard !Task.isCancelled, storage != nil else { return nil }
        let started = now()
        let dataPath = root == "/" ? "/System/Volumes/Data" : root
        guard let rootStamp = Stamp(root, dates: false),
              let data = Stamp(dataPath, dates: false), let journal = events.identity(data.device),
              (rootStamp.device == data.device || rootStamp.readOnly), !data.readOnly else { return nil }
        let cursor = events.current(data.device, started)
        guard cursor != 0, cursor != UInt64.max else { return nil }
        let scope = Scope(user: geteuid(), group: getegid(), root: rootStamp, data: data,
                          journal: journal, system: ProcessInfo.processInfo.operatingSystemVersionString)
        var branches = [String: Stamp]()
        for path in Self.allowed {
            let absolute = (root == "/" ? "" : root) + path
            if let stamp = Stamp(absolute, dates: true), stamp.device == rootStamp.device || stamp.device == data.device {
                branches[path] = stamp
            }
        }
        return Baseline(started: started, cursor: cursor, scope: scope, branches: branches)
    }

    /// Bind each row to the readable directory, owner, permissions and mount.
    /// Do not probe protected user folders or request new TCC access for a preview.
    private struct Stamp: Codable, Equatable {
        let device: dev_t
        let volume: Int32
        let inode: ino_t
        let owner: uid_t
        let group: gid_t
        let permissions: mode_t
        let readOnly: Bool
        let changed: Int
        let nanoseconds: Int

        init?(_ path: String, dates: Bool) {
            let fd = open(path, O_DIRECTORY | O_NOFOLLOW_ANY | O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var st = stat(), fs = statfs()
            guard fstat(fd, &st) == 0, fstatfs(fd, &fs) == 0, fs.f_flags & UInt32(MNT_LOCAL) != 0,
                  faccessat(fd, ".", R_OK | X_OK, 0) == 0 else { return nil }
            device = st.st_dev
            volume = fs.f_fsid.val.0
            inode = st.st_ino
            owner = st.st_uid
            group = st.st_gid
            permissions = st.st_mode
            readOnly = fs.f_flags & UInt32(MNT_RDONLY) != 0
            changed = dates ? st.st_ctimespec.tv_sec : 0
            nanoseconds = dates ? st.st_ctimespec.tv_nsec : 0
        }
    }
}

/// Only touch a small app-owned file inside the local Darwin user cache.
/// Refuse symlinks, shared directories, foreign owners and oversized data.
private struct SummaryStorage: Sendable {
    private static let limit = 16 * 1024
    private static let name = "org.cleanupview.Startup"
    private static let file = "summary-v1.json"
    let parent: String
    var directory: String { parent + "/" + Self.name }

    static var system: SummaryStorage? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, buffer.count)
        guard length > 1 && length <= buffer.count else { return nil }
        let reported = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        let path = reported.hasPrefix("/var/") ? "/private" + reported : reported
        guard path.hasPrefix("/private/var/") else { return nil }
        return Self(parent: URL(fileURLWithPath: path, isDirectory: true).path)
    }

    func read() -> Data? {
        guard let dir = openDirectory(create: false) else { return nil }
        defer { unlock(dir) }
        return read(in: dir)
    }

    private func read(in dir: Int32) -> Data? {
        let fd = openat(dir, Self.file, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, Self.owned(info), info.st_size > 0, info.st_size <= Self.limit else { return nil }
        var data = Data(count: Int(info.st_size))
        let count = data.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        return count == info.st_size ? data : nil
    }

    // Never hold the directory lock across FSEvents replay. Compare inside the
    // lock to avoid replacing another process's update made during that gap.
    func save(_ data: Data, replacing prior: Data?) {
        guard data.count <= Self.limit, let dir = openDirectory(create: true) else { return }
        defer { unlock(dir) }
        guard read(in: dir) == prior else { return }
        let temp = "staging-" + UUID().uuidString
        let fd = openat(dir, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer {
            close(fd)
            _ = unlinkat(dir, temp, 0)
        }
        let count = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        guard count == data.count else { return }
        var info = stat()
        if fstatat(dir, Self.file, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard Self.owned(info) else { return }
        } else if errno != ENOENT { return }
        _ = renameat(dir, temp, dir, Self.file)
    }

    func remove(matching expected: Data? = nil) {
        guard let dir = openDirectory(create: false) else { return }
        defer { unlock(dir) }
        if let expected, read(in: dir) != expected { return }
        var info = stat()
        if fstatat(dir, Self.file, &info, AT_SYMLINK_NOFOLLOW) == 0 && Self.owned(info) {
            _ = unlinkat(dir, Self.file, 0)
        }
    }

    private static func owned(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_uid == geteuid() &&
            info.st_mode & 0o077 == 0 && info.st_nlink == 1
    }

    private func unlock(_ directory: Int32) {
        flock(directory, LOCK_UN)
        close(directory)
    }

    private func openDirectory(create: Bool) -> Int32? {
        let flags = O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY | O_RDONLY
        let root = open(parent, flags)
        guard root >= 0 else { return nil }
        defer { close(root) }
        var st = stat()
        guard fstat(root, &st) == 0, st.st_uid == geteuid(), st.st_mode & 0o022 == 0 else { return nil }
        if create && mkdirat(root, Self.name, 0o700) != 0 && errno != EEXIST { return nil }
        let dir = openat(root, Self.name, flags)
        guard dir >= 0 else { return nil }
        guard fstat(dir, &st) == 0, st.st_uid == geteuid(), st.st_mode & 0o077 == 0,
              flock(dir, LOCK_EX | LOCK_NB) == 0 else {
            close(dir)
            return nil
        }
        return dir
    }
}
