import Darwin
import Foundation

enum SoftwareError: LocalizedError {
    case invalidated, unreadable, restricted(String)

    var errorDescription: String? {
        switch self {
        case .invalidated: "应用或关联项目已变化，请刷新后重试。"
        case .unreadable: "无法完整读取此位置，请检查访问权限。"
        case .restricted(let reason): reason
        }
    }
}

/// Retain metadata, never open the application's executable or user documents.
struct SoftwareNode: Hashable, Sendable {
    let device: UInt64
    let inode: UInt64
    let seconds: Int64
    let nanoseconds: Int64
    let bytes: Int64
    let size: Int64
    let mode: mode_t
    let flags: UInt32
    let owner: uid_t
    let links: nlink_t

    init(_ s: stat) {
        device = UInt64(UInt32(bitPattern: s.st_dev))
        inode = s.st_ino
        seconds = Int64(s.st_ctimespec.tv_sec)
        nanoseconds = Int64(s.st_ctimespec.tv_nsec)
        bytes = max(0, s.st_blocks) * 512
        size = s.st_size
        mode = s.st_mode
        flags = s.st_flags
        owner = s.st_uid
        links = s.st_nlink
    }

    var isDirectory: Bool { mode & S_IFMT == S_IFDIR }
    var isFile: Bool { mode & S_IFMT == S_IFREG }
    var isLink: Bool { mode & S_IFMT == S_IFLNK }
    var hasLocalData: Bool { flags & UInt32(SF_DATALESS) == 0 }
    var isLocked: Bool {
        flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND | SF_RESTRICTED | SF_NOUNLINK | UF_DATAVAULT | SF_FIRMLINK) != 0
    }
}

struct SoftwareDirectoryID: Hashable, Sendable {
    let device: UInt64
    let inode: UInt64
}

private let softwareReadFlags = O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY | O_RDONLY

/// Directory handles anchor all relative lookups. Catalog, size, and execution
/// checks use the same rules even when an intermediate component is replaced.
final class SoftwareFolder {
    private let descriptor: Int32
    let node: SoftwareNode

    var id: SoftwareDirectoryID { .init(device: node.device, inode: node.inode) }
    var isWritable: Bool { faccessat(descriptor, ".", W_OK | X_OK, 0) == 0 }

    convenience init(_ url: URL) throws {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.pathComponents.contains(".."),
              !url.path.utf8.contains(0) else { throw SoftwareError.unreadable }
        try self.init(parent: AT_FDCWD, name: url.path, matching: nil)
        var volume = statfs()
        guard fstatfs(descriptor, &volume) == 0, (volume.f_flags & UInt32(MNT_LOCAL)) != 0
        else { throw SoftwareError.unreadable }
    }

    private init(parent: Int32, name: String, matching expected: SoftwareNode?) throws {
        let fd = openat(parent, name, softwareReadFlags | O_DIRECTORY)
        if fd < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var attributes = stat()
        guard fstat(fd, &attributes) == 0 else { close(fd); throw SoftwareError.unreadable }
        let actual = SoftwareNode(attributes)
        guard actual.hasLocalData, expected == nil || expected == actual else {
            close(fd)
            throw SoftwareError.invalidated
        }
        descriptor = fd
        node = actual
    }

    deinit { close(descriptor) }

    func child(_ name: String, node: SoftwareNode) throws -> SoftwareFolder {
        guard node.isDirectory, node.hasLocalData, node.device == self.node.device else {
            throw SoftwareError.unreadable
        }
        return try SoftwareFolder(parent: descriptor, name: name, matching: node)
    }

    func inspect(_ name: String) throws -> SoftwareNode? {
        var info = stat()
        guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return nil }
            throw SoftwareError.unreadable
        }
        return SoftwareNode(info)
    }

    /// A fresh file description keeps independent traversals from sharing an offset.
    func visit(_ body: (String) throws -> Void) throws {
        let fd = openat(descriptor, ".", softwareReadFlags | O_DIRECTORY)
        guard fd >= 0 else { throw SoftwareError.unreadable }
        guard let stream = fdopendir(fd) else { close(fd); throw SoftwareError.unreadable }
        defer { closedir(stream) }
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw SoftwareError.unreadable }
                break
            }
            let count = Int(entry.pointee.d_namlen)
            let label = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(bytes: $0.prefix(count), encoding: .utf8)
            }
            guard let label else { throw SoftwareError.unreadable }
            if label != "." && label != ".." { try body(label) }
        }
    }

    private func subfolder(_ name: String) throws -> SoftwareFolder? {
        guard let item = try inspect(name) else { return nil }
        return try child(name, node: item)
    }

    struct Metadata {
        let dictionary: [String: Any]
        let stamp: SoftwareNode
        let executable: SoftwareNode?
        let hasService: Bool
    }

    /// Only a package's bounded, local Info.plist is parsed. Do not instantiate
    /// Bundle instances from untrusted applications, which also caches old metadata.
    func manifest() throws -> Metadata {
        guard let contents = try subfolder("Contents"),
              let stamp = try contents.inspect("Info.plist"),
              stamp.device == node.device, stamp.isFile, stamp.hasLocalData,
              (1...4_194_304).contains(stamp.size) else { throw SoftwareError.unreadable }
        let fd = openat(contents.descriptor, "Info.plist", softwareReadFlags)
        guard fd >= 0 else { throw SoftwareError.unreadable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, stamp == SoftwareNode(info),
              let data = try handle.read(upToCount: Int(stamp.size)), data.count == stamp.size,
              let value = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              fstat(fd, &info) == 0, stamp == SoftwareNode(info)
        else { throw SoftwareError.unreadable }

        var executable: SoftwareNode?
        if let name = value["CFBundleExecutable"] as? String, SoftwarePolicy.isComponent(name),
           let binaries = try contents.subfolder("MacOS"), let file = try binaries.inspect(name),
           file.isFile, file.hasLocalData, file.device == node.device, file.mode & 0o111 != 0 {
            executable = file
        }
        let library = try contents.subfolder("Library")
        let service = try library?.inspect("SystemExtensions") != nil || library?.inspect("LaunchDaemons") != nil
        return Metadata(dictionary: value, stamp: stamp, executable: executable, hasService: service)
    }
}

struct SoftwareTree: Hashable, Sendable {
    let bytes: Int64
    let proof: Int
    let partial: Bool
    let restriction: String?

    /// A compact, per-run change detector. No file-name array or content hashes.
    /// Cross-volume nodes and cloud placeholders make the entire target read-only.
    static func read(_ folder: SoftwareFolder, data: Bool) throws -> Self {
        var walk = Walker(data: data)
        do {
            try walk.descend(folder, depth: 0)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            walk.partial = true
        }
        return SoftwareTree(bytes: walk.bytes, proof: walk.hash.finalize(), partial: walk.partial,
                            restriction: walk.partial ? "部分内容无法核实" : walk.restriction)
    }

    private struct Walker {
        let data: Bool
        var bytes: Int64 = 0
        var hash = Hasher()
        var partial = false
        var restriction: String?
        var multiplyLinked = Set<UInt64>()

        mutating func descend(_ folder: SoftwareFolder, depth: Int) throws {
            guard depth < 96 else { throw SoftwareError.unreadable }
            count(folder.node)
            try folder.visit { name in
                guard let value = try folder.inspect(name), value.hasLocalData,
                      value.device == folder.node.device else {
                    partial = true
                    return
                }
                hash.combine(name)
                if !data && depth == 0 && !["Contents", ".DS_Store", "Icon\r"].contains(name) {
                    restriction = "应用包顶层含有额外项目，请在访达中核实"
                }
                if data && restriction == nil && !SoftwarePolicy.isDisposable(name, node: value) {
                    restriction = "包含个人资料、共享项目或无法确认的文件"
                }
                if value.isDirectory {
                    try descend(folder.child(name, node: value), depth: depth + 1)
                } else {
                    count(value)
                    if !value.isFile && !value.isLink { restriction = "包含特殊文件" }
                }
            }
            guard try folder.inspect(".") == folder.node else { throw SoftwareError.invalidated }
            hash.combine(depth)
        }

        mutating func count(_ value: SoftwareNode) {
            hash.combine(value)
            if value.isLocked || (value.owner != getuid() && (data || value.owner != 0)) {
                restriction = "包含受保护或其他用户的项目"
            }
            if !value.isDirectory && value.links > 1 {
                guard multiplyLinked.count < 65_536 else { partial = true; return }
                guard multiplyLinked.insert(value.inode).inserted else { return }
            }
            let (sum, overflow) = bytes.addingReportingOverflow(value.bytes)
            if overflow { partial = true } else { bytes = sum }
        }
    }
}
