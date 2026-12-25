import Darwin
import Foundation

public struct StartupInventory: Sendable {
    public struct Entry: Identifiable, Sendable {
        public enum Source: String, Sendable {
            case account = "用户代理"
            case computer = "全局代理"
            case daemon = "后台服务"
        }
        public enum Check: String, Sendable {
            case present = "找到程序"
            case missing = "未找到程序"
            case unverified = "需确认"
            case unreadable = "无法读取配置"
        }

        public var id: URL { file }
        public let file: URL
        public let label: String
        public let source: Source
        public let check: Check
    }

    public let entries: [Entry]
    public let partial: Bool
}

extension MaintenanceProbe {
    /// A launch plist describes an installation, not its current enabled state.
    /// The OS owns login item and background approval state.
    public func startupItems() throws -> StartupInventory {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = [
            StartupFolder(url: home.appending(path: "Library/LaunchAgents"), source: .account),
            StartupFolder(url: URL(filePath: "/Library/LaunchAgents"), source: .computer),
            StartupFolder(url: URL(filePath: "/Library/LaunchDaemons"), source: .daemon)
        ]
        let local = ["/Applications/", "/Library/PrivilegedHelperTools/", "/Library/Application Support/",
                     "/Library/Frameworks/", "/System/Library/", "/usr/bin/", "/usr/libexec/", "/usr/sbin/",
                     "/bin/", "/sbin/", "/opt/homebrew/", home.appending(path: "Applications").path + "/"]
        return try StartupInspection(roots: roots, local: local).read()
    }
}

struct StartupFolder: Sendable {
    let url: URL
    let source: StartupInventory.Entry.Source
}

struct StartupInspection: Sendable {
    typealias Entry = StartupInventory.Entry
    let roots: [StartupFolder]
    let local: [String]
    private let flags = O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK | O_RDONLY

    func read() throws -> StartupInventory {
        var records = [Entry]()
        var partial = false
        var remaining = 32 * 1024 * 1024
        for folder in roots {
            try Task.checkCancellation()
            let descriptor = open(folder.url.path, flags | O_DIRECTORY)
            guard descriptor >= 0 else {
                if errno != ENOENT { partial = true }
                continue
            }
            var volume = statfs()
            guard fstatfs(descriptor, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
                  let stream = fdopendir(descriptor) else {
                close(descriptor)
                partial = true
                continue
            }
            defer { closedir(stream) }
            while true {
                try Task.checkCancellation()
                errno = 0
                guard let next = readdir(stream) else {
                    if errno != 0 { partial = true }
                    break
                }
                let length = Int(next.pointee.d_namlen)
                guard let name = withUnsafeBytes(of: &next.pointee.d_name, {
                    String(bytes: $0.prefix(length), encoding: .utf8)
                }) else { partial = true; continue }
                guard !name.hasPrefix("."), name.lowercased().hasSuffix(".plist") else { continue }
                guard records.count < 2048, remaining > 0 else { partial = true; break }
                let file = folder.url.appending(path: name, directoryHint: .notDirectory)
                let entry = autoreleasepool {
                    inspect(file: file, directory: descriptor, name: name, source: folder.source, remaining: &remaining)
                }
                if entry.check == .unreadable { partial = true }
                records.append(entry)
            }
        }
        records.sort {
            if ($0.check == .missing) != ($1.check == .missing) { return $0.check == .missing }
            return $0.label.localizedStandardCompare($1.label) == .orderedAscending
        }
        return StartupInventory(entries: records, partial: partial)
    }

    private func inspect(file: URL, directory: Int32, name: String, source: Entry.Source, remaining: inout Int) -> Entry {
        let fallback = Entry(file: file, label: name, source: source, check: .unreadable)
        var expected = stat()
        guard fstatat(directory, name, &expected, AT_SYMLINK_NOFOLLOW) == 0,
              expected.st_mode & S_IFMT == S_IFREG, expected.st_flags & UInt32(SF_DATALESS) == 0,
              expected.st_uid == getuid() || expected.st_uid == 0, expected.st_nlink == 1,
              expected.st_size > 0, expected.st_size <= min(remaining, 512 * 1024) else { return fallback }
        let fd = openat(directory, name, flags)
        guard fd >= 0 else { return fallback }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var actual = stat()
        guard fstat(fd, &actual) == 0, actual.st_ino == expected.st_ino, actual.st_dev == expected.st_dev,
              actual.st_flags & UInt32(SF_DATALESS) == 0, actual.st_size == expected.st_size else { return fallback }
        remaining -= Int(actual.st_size)
        guard let data = try? handle.read(upToCount: Int(actual.st_size)), data.count == actual.st_size,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let label = plist["Label"] as? String, !label.isEmpty, label.utf8.count < 1024,
              label.rangeOfCharacter(from: .controlCharacters) == nil else { return fallback }
        // Launch arguments can contain tokens. Don't retain or display any arguments.
        let program = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first
        return Entry(file: file, label: label, source: source, check: programCheck(program))
    }

    private func programCheck(_ path: String?) -> Entry.Check {
        guard let path, path.hasPrefix("/"), !path.utf8.contains(0), !path.split(separator: "/").contains(".."),
              local.contains(where: path.hasPrefix) else { return .unverified }
        var metadata = stat()
        guard fstatat(AT_FDCWD, path, &metadata, AT_SYMLINK_NOFOLLOW_ANY) == 0 else {
            return errno == ENOENT ? .missing : .unverified
        }
        guard metadata.st_mode & S_IFMT == S_IFREG, metadata.st_mode & 0o111 != 0,
              metadata.st_flags & UInt32(SF_DATALESS) == 0 else { return .unverified }
        return .present
    }
}
