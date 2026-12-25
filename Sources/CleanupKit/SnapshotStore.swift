import Darwin
import Foundation

/// The two databases and their journal checkpoint always travel together.
/// Only a private clone is opened for writing. A single directory exchange
/// commits a complete generation without disturbing existing readers.
final class SnapshotStore: Sendable {
    private static let name = "org.cleanupview.Inventory"
    private static let active = "current"
    private static let pending = "pending"
    private static let databases = ["inventory.sqlite", "space.sqlite"]
    private static let seal = "manifest.plist"
    private static let draft = "manifest.partial"
    private static let maxBytes = 4 * 1024 * 1024
    private static let readFlags = O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY | O_RDONLY

    let directory: String
    private let identity: Identity

    convenience init?(createIfMissing: Bool = true) {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let count = confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, buffer.count)
        guard count > 1, count <= buffer.count else { return nil }
        let reported = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        let absolute = reported.hasPrefix("/var/") ? "/private" + reported : reported
        guard absolute.hasPrefix("/private/var/") else { return nil }
        self.init(parent: URL(fileURLWithPath: absolute, isDirectory: true), createIfMissing: createIfMissing)
    }

    init?(parent: URL, createIfMissing: Bool = true) {
        guard parent.isFileURL, !parent.path.utf8.contains(0) else { return nil }
        let fd = open(parent.path, Self.readFlags | O_DIRECTORY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var attributes = stat(), fs = statfs()
        guard fstat(fd, &attributes) == 0, attributes.st_uid == geteuid(),
              attributes.st_mode & 0o022 == 0, fstatfs(fd, &fs) == 0,
              fs.f_flags & UInt32(MNT_LOCAL) != 0,
              !createIfMissing || mkdirat(fd, Self.name, 0o700) == 0 || errno == EEXIST,
              let root = Folder(at: fd, path: Self.name),
              root.id.device == attributes.st_dev else { return nil }
        directory = parent.appendingPathComponent(Self.name, isDirectory: true).path
        identity = root.id
    }

    func manifest() -> Data? {
        guard let root = locked(), let active = current(in: root) else { return nil }
        return active.payload
    }

    func restore(into target: URL, matching expected: Data) -> Bool {
        guard target.isFileURL, let root = locked(), let active = current(in: root),
              active.payload == expected,
              let scratch = Folder(path: target.path), scratch.names() == [] else { return false }
        var created = [String: Stamp]()
        var complete = false
        defer {
            if !complete { scratch.remove(created) }
        }
        for name in Self.databases {
            guard !Task.isCancelled, let source = active.record.files[name],
                  scratch.clone(name, from: active.folder, expecting: source, created: &created)
            else { return false }
        }
        complete = !Task.isCancelled && scratch.matches(target.path) &&
            scratch.names() == Set(Self.databases) && scratch.stamps() == created &&
            current(in: root)?.record == active.record && root.matches(directory)
        return complete
    }

    /// Compare-and-swap protects an earlier, slower scan from overwriting a
    /// newer generation published by a different window or process.
    @discardableResult
    func publish(from source: URL, manifest: Data, replacing previous: Data?) -> Bool {
        guard source.isFileURL, !manifest.isEmpty, manifest.count <= Self.maxBytes,
              !Task.isCancelled, let scratch = Folder(path: source.path),
              scratch.names() == Set(Self.databases), let original = scratch.stamps(),
              let root = locked(), current(in: root)?.payload == previous else { return false }

        // A crash can leave the build in progress, or the old generation just
        // after the exchange. Neither is the active checkpoint.
        guard discardPending(in: root),
              mkdirat(root.fd, Self.pending, 0o700) == 0,
              let stage = Folder(at: root.fd, path: Self.pending) else { return false }
        defer { _ = discardPending(in: root) }
        guard stage.write(stage.marker, contents: { _ in manifest }),
              let marker = stage.file(stage.marker) else { return false }

        var files = [String: Stamp]()
        for name in Self.databases {
            guard !Task.isCancelled, let expected = original[name],
                  stage.clone(name, from: scratch, expecting: expected, created: &files, sync: true)
            else { return false }
        }
        let sealed = stage.write(Self.draft) { sealID in
            let record = Record(version: 1, owner: identity, generation: stage.id,
                                receipt: sealID, marker: marker, files: files)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            return try? encoder.encode(record)
        }
        guard sealed, renameatx_np(stage.fd, Self.draft, stage.fd, Self.seal, UInt32(RENAME_EXCL)) == 0,
              fsync(stage.fd) == 0, stage.stamps() == files,
              stage.file(stage.marker) == marker,
              scratch.stamps() == original, scratch.names() == Set(Self.databases),
              scratch.matches(source.path), stage.matches(Self.pending, at: root.fd),
              root.matches(directory), !Task.isCancelled else { return false }

        let exchange: UInt32
        if let old = Folder(at: root.fd, path: Self.active) {
            guard managed(old), current(in: root)?.payload == previous,
                  old.matches(Self.active, at: root.fd) else { return false }
            exchange = UInt32(RENAME_SWAP)
        } else {
            guard previous == nil && root.absent(Self.active) else { return false }
            exchange = UInt32(RENAME_EXCL)
        }
        guard renameatx_np(root.fd, Self.pending, root.fd, Self.active, exchange) == 0 else { return false }
        _ = fsync(root.fd)
        return true
    }

    @discardableResult
    func clear() -> Bool {
        guard let root = locked(), discardPending(in: root), root.matches(directory) else { return false }
        if root.absent(Self.active) { return true }
        guard let old = Folder(at: root.fd, path: Self.active), managed(old),
              old.matches(Self.active, at: root.fd), root.matches(directory),
              renameatx_np(root.fd, Self.active, root.fd, Self.pending, UInt32(RENAME_EXCL)) == 0,
              discardPending(in: root) else { return false }
        _ = fsync(root.fd)
        return root.matches(directory) && root.absent(Self.active) && root.absent(Self.pending)
    }

    // Each operation opens a distinct file description, including calls
    // through the same instance. The lock is never held while scanning.
    private func locked() -> Folder? {
        guard let root = Folder(path: directory), root.id == identity else { return nil }
        for _ in 0..<50 {
            if flock(root.fd, LOCK_EX | LOCK_NB) == 0 {
                root.ownsLock = true
                return root.matches(directory) ? root : nil
            }
            guard errno == EWOULDBLOCK, !Task.isCancelled else { return nil }
            usleep(2_000)
        }
        return nil
    }

    private struct Record: Codable, Equatable {
        let version: Int
        let owner, generation, receipt: Identity
        let marker: Stamp
        let files: [String: Stamp]
    }

    private func receipt(_ folder: Folder) -> Record? {
        guard let data = folder.read(Self.seal, limit: 16_384),
              let record = try? PropertyListDecoder().decode(Record.self, from: data),
              record.version == 1, record.owner == identity, record.generation == folder.id,
              record.receipt == folder.file(Self.seal)?.id else { return nil }
        return record
    }

    private func current(in root: Folder) -> (folder: Folder, record: Record, payload: Data)? {
        guard let folder = Folder(at: root.fd, path: Self.active), folder.id.device == identity.device,
              folder.names() == Set(Self.databases + [folder.marker, Self.seal]),
              let record = receipt(folder), record.files == folder.stamps(),
              let data = folder.read(folder.marker, limit: Self.maxBytes),
              record.marker == folder.file(folder.marker),
              folder.matches(Self.active, at: root.fd), root.matches(directory) else { return nil }
        return (folder, record, data)
    }

    // Never recursively remove a directory or an unrecognized entry. A
    // marker identifies the generation even when its manifest was interrupted.
    private func managed(_ folder: Folder, pending: Bool = false) -> Bool {
        guard folder.id.device == identity.device, let marker = folder.file(folder.marker),
              let names = folder.names(), names.isSubset(of: Self.databases + [folder.marker, Self.seal, Self.draft]),
              names.allSatisfy({ folder.file($0) != nil }) else { return false }
        // Unfinished staging operations may not have written their receipt.
        guard names.contains(Self.seal) else { return pending }
        guard !names.contains(Self.draft), let record = receipt(folder), record.marker.id == marker.id else { return false }
        return Self.databases.allSatisfy { !names.contains($0) || record.files[$0]?.id == folder.file($0)?.id }
    }

    private func discardPending(in root: Folder) -> Bool {
        guard let folder = Folder(at: root.fd, path: Self.pending) else { return root.absent(Self.pending) }
        guard root.matches(directory), folder.matches(Self.pending, at: root.fd),
              let names = folder.names(), names.isEmpty || managed(folder, pending: true) else { return false }
        for name in Self.databases + [Self.seal, Self.draft, folder.marker] where names.contains(name) {
            guard folder.file(name) != nil, unlinkat(folder.fd, name, 0) == 0 else { return false }
        }
        return folder.matches(Self.pending, at: root.fd) && unlinkat(root.fd, Self.pending, AT_REMOVEDIR) == 0
    }

    private struct Identity: Codable, Equatable {
        let device: dev_t
        let inode: ino_t
        let birth: Timestamp

        init(_ st: stat) {
            device = st.st_dev
            inode = st.st_ino
            birth = Timestamp(st.st_birthtimespec)
        }
    }

    private struct Timestamp: Codable, Equatable {
        let seconds, nanos: Int
        init(_ value: timespec) { seconds = value.tv_sec; nanos = value.tv_nsec }
    }

    private struct Stamp: Codable, Equatable {
        let id: Identity
        let size: off_t
        let changed, modified: Timestamp

        init?(_ st: stat) {
            guard st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
                  st.st_uid == geteuid(), st.st_mode & 0o7777 == 0o600 else { return nil }
            id = Identity(st)
            size = st.st_size
            changed = Timestamp(st.st_ctimespec)
            modified = Timestamp(st.st_mtimespec)
        }
    }

    private final class Folder {
        let fd: Int32
        let id: Identity
        var marker: String { ".cleanupview-\(id.inode)-\(id.birth.seconds)-\(id.birth.nanos)" }

        init?(at parent: Int32 = AT_FDCWD, path: String) {
            guard !path.utf8.contains(0) else { return nil }
            let handle = openat(parent, path, readFlags | O_DIRECTORY)
            guard handle >= 0 else { return nil }
            var st = stat()
            guard fstat(handle, &st) == 0, st.st_uid == geteuid(), st.st_mode & 0o7777 == 0o700 else {
                close(handle)
                return nil
            }
            fd = handle
            id = Identity(st)
        }

        var ownsLock = false

        deinit {
            if ownsLock { flock(fd, LOCK_UN) }
            close(fd)
        }

        func matches(_ name: String, at parent: Int32 = AT_FDCWD) -> Bool {
            Folder(at: parent, path: name)?.id == id
        }

        func names() -> Set<String>? {
            let copy = openat(fd, ".", readFlags | O_DIRECTORY)
            guard copy >= 0 else { return nil }
            guard let stream = fdopendir(copy) else { close(copy); return nil }
            defer { closedir(stream) }
            var entries = Set<String>()
            while true {
                errno = 0
                guard let item = readdir(stream) else { return errno == 0 ? entries : nil }
                guard let name = withUnsafePointer(to: &item.pointee.d_name, {
                    String(validatingCString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
                }) else { return nil }
                if name == "." || name == ".." { continue }
                entries.insert(name)
                if entries.count > 4 { return nil }
            }
        }

        func file(_ name: String) -> Stamp? {
            var st = stat()
            guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
            return Stamp(st)
        }

        func absent(_ name: String) -> Bool {
            var st = stat()
            return fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT
        }

        func stamps() -> [String: Stamp]? {
            var files = [String: Stamp]()
            for name in databases {
                guard let stamp = file(name), stamp.size > 0 else { return nil }
                files[name] = stamp
            }
            return files
        }

        func remove(_ files: [String: Stamp]) {
            for (name, stamp) in files where file(name) == stamp { _ = unlinkat(fd, name, 0) }
        }

        func clone(_ name: String, from source: Folder, expecting expected: Stamp,
                   created: inout [String: Stamp], sync: Bool = false) -> Bool {
            let input = openat(source.fd, name, readFlags)
            guard input >= 0 else { return false }
            defer { close(input) }
            var st = stat()
            guard fstat(input, &st) == 0, Stamp(st) == expected,
                  fclonefileat(input, fd, name, UInt32(CLONE_NOOWNERCOPY)) == 0,
                  let copy = file(name) else { return false }
            created[name] = copy
            guard copy.size == expected.size, copy.id != expected.id,
                  source.file(name) == expected else { return false }
            if sync {
                let output = openat(fd, name, readFlags)
                guard output >= 0 else { return false }
                defer { close(output) }
                guard fsync(output) == 0 else { return false }
            }
            return true
        }

        func write(_ name: String, contents: (Identity) -> Data?) -> Bool {
            let output = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
            guard output >= 0 else { return false }
            defer { close(output) }
            var st = stat()
            guard fstat(output, &st) == 0, let data = contents(Identity(st)) else { return false }
            let count = data.withUnsafeBytes { Darwin.write(output, $0.baseAddress, $0.count) }
            return count == data.count && fsync(output) == 0
        }

        func read(_ name: String, limit: Int) -> Data? {
            guard let expected = file(name), expected.size > 0, expected.size <= limit else { return nil }
            let input = openat(fd, name, readFlags)
            guard input >= 0 else { return nil }
            defer { close(input) }
            var st = stat()
            guard fstat(input, &st) == 0, Stamp(st) == expected else { return nil }
            var data = Data(count: Int(expected.size))
            let count = data.withUnsafeMutableBytes { Darwin.read(input, $0.baseAddress, $0.count) }
            guard count == data.count, file(name) == expected else { return nil }
            return data
        }
    }
}
