import Darwin
import Foundation

/// A receipt is useful only while the two directories and the object in the
/// Trash still have the identities observed during the move.
struct RecoveryReceipt: Codable {
    let original: String
    let destination: String
    let sourceFolder: RecoveryNode
    let bin: RecoveryNode
    let stamp: RecoveryStamp
    let changed: Int
    let nanos: Int
}

struct RecoveryNode: Codable, Equatable {
    let device: UInt64
    let inode: UInt64
    let born: Int
    let nanos: Int

    init(_ s: stat) {
        device = UInt64(UInt32(bitPattern: s.st_dev))
        inode = s.st_ino
        born = s.st_birthtimespec.tv_sec
        nanos = s.st_birthtimespec.tv_nsec
    }
}

struct RecoveryStamp: Codable, Equatable {
    let node: RecoveryNode
    let kind: MoveCandidate.Kind
    let size: Int64
    let modified: Int
    let nanos: Int

    init(_ s: stat, kind: MoveCandidate.Kind) throws {
        guard s.st_uid == getuid(), s.st_flags & RecoveryPolicy.unsafe == 0,
              s.st_mode & S_IFMT == (kind == .file ? S_IFREG : S_IFDIR),
              kind != .file || s.st_nlink == 1 else { throw RecoveryIssue.protected }
        node = RecoveryNode(s)
        self.kind = kind
        size = s.st_size
        modified = s.st_mtimespec.tv_sec
        nanos = s.st_mtimespec.tv_nsec
    }
}

struct RecoveryTicket {
    let source: URL
    let parent: RecoveryNode
    let stamp: RecoveryStamp
}

struct RecoveryPolicy {
    static let unsafe = UInt32(UF_IMMUTABLE | SF_IMMUTABLE | SF_APPEND | UF_APPEND | SF_RESTRICTED |
                               SF_DATALESS | SF_NOUNLINK | UF_DATAVAULT | SF_FIRMLINK)
    private let home: String
    private let bin: URL?
    private let exclusions: Set<String>
    private let parents: Set<String>

    init(home: URL, history: URL, trash: URL?, protected: [String]) throws {
        guard geteuid() == getuid(), getuid() != 0 else { throw RecoveryIssue.protected }
        self.home = Self.key(home.path)
        bin = trash
        var paths = Set<String>()
        var parents = Set<String>()
        for path in protected + [history.path] + [trash?.path].compactMap({ $0 }) {
            guard path.hasPrefix("/"), !path.utf8.contains(0), !path.split(separator: "/").contains("..")
            else { throw RecoveryIssue.protected }
            var cursor = Self.key(path)
            paths.insert(cursor)
            while let slash = cursor.lastIndex(of: "/") {
                cursor.removeSubrange(slash...)
                parents.insert(cursor)
            }
        }
        exclusions = paths
        self.parents = parents
    }

    private static func key(_ path: String) -> String {
        let clean = path.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
        return "/" + clean.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func valid(_ url: URL) -> Bool {
        let path = url.path
        let components = path.split(separator: "/")
        return url.isFileURL && (url.host ?? "").isEmpty && url.query == nil && url.fragment == nil
            && url.user == nil && path.hasPrefix("/") && !path.utf8.contains(0)
            && !path.contains("//") && !components.contains("..") && !components.contains(".")
            && !components.isEmpty && !url.path(percentEncoded: true).lowercased().contains("%2f")
    }

    func checkPath(_ url: URL, kind: MoveCandidate.Kind) throws {
        guard Self.valid(url) else { throw RecoveryIssue.protected }
        let path = Self.key(url.path)
        var cursor = path
        guard !parents.contains(path), !exclusions.contains("/") else { throw RecoveryIssue.protected }
        while let slash = cursor.lastIndex(of: "/") {
            guard !exclusions.contains(cursor) else { throw RecoveryIssue.protected }
            cursor.removeSubrange(slash...)
        }
        let userPath = path.hasPrefix(home + "/")
        if bin != nil && !userPath { throw RecoveryIssue.protected }
        let relative = userPath ? String(path.dropFirst(home.count)) : path
        let components = relative.split(separator: "/").map(String.init)
        guard let name = components.last else { throw RecoveryIssue.protected }
        switch kind {
        case .application:
            guard components.first == "applications", (2...3).contains(components.count),
                  components.count == 2 || !components[1].contains("."),
                  name.hasSuffix(".app"), name != "cleanupview.app", !name.hasPrefix("."),
                  path != Self.key(Bundle.main.bundleURL.path)
            else { throw RecoveryIssue.protected }
        case .appCache:
            guard userPath, components.count == 3, components[0] == "library",
                  ["caches", "logs"].contains(components[1]),
                  !name.hasPrefix("com.apple."), !name.hasPrefix("com.cleanupview."), name != "com.apple",
                  !name.hasPrefix("group."), !name.hasPrefix("system."), !name.hasPrefix("apple."),
                  name.contains("."), !name.split(separator: ".", omittingEmptySubsequences: false).contains(""),
                  name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0) })
            else { throw RecoveryIssue.protected }
        case .file:
            let outside = ["/volumes/", "/users/shared/", "/private/tmp/", "/private/var/folders/"]
            guard userPath || outside.contains(where: path.hasPrefix),
                  !name.hasPrefix("."), !Self.forbiddenFile(name),
                  !components.contains(where: Self.forbiddenComponent)
            else { throw RecoveryIssue.protected }
            if components.contains("library") || components.contains(where: { $0.hasPrefix(".") }) {
                guard userPath, Self.knownCache(components) else { throw RecoveryIssue.protected }
            }
        }
    }

    private static let blocked: Set<String> = [
        ".trash", ".trashes", ".ssh", ".aws", ".gnupg", ".git", ".svn", ".hg",
        "cloudstorage", "mobile documents", "icloud drive", "mail", "messages", "keychains",
        "secrets", "credentials", "backups", "backup", "backups.backupdb", "mobilesync",
        "sessions", "archived_sessions", "conversations", "attachments", "worktrees", "generated_images",
        "cookies", "login data", "history", "web data", "service worker", "indexeddb", "local storage",
        "extension state", "extensions", "session storage", "local state", "preferences",
        "configuration", "config", "memories", "deliverables", "approved", "releaseprep", "private keys",
        "timemachine", "blobs", "workspaces", "models", "archives", "node_modules", "pods"
    ]
    private static let packageSuffixes: Set<String> = [
        "app", "appex", "xpc", "framework", "bundle", "photoslibrary", "photolibrary", "mailbundle",
        "mbox", "xcodeproj", "xcarchive", "xcworkspace", "sparsebundle", "backupdb", "vmwarevm",
        "pvm", "vmbundle", "keychain", "keychain-db", "plugin", "download", "icloud", "playground", "rtfd"
    ]
    private static let privateSuffixes: Set<String> = [
        "pem", "p12", "pfx", "key", "kdbx", "cer", "mobileprovision", "part", "crdownload", "opdownload",
        "sqlite", "sqlite3", "db", "ssh", "cert", "lock", "shm", "wal"
    ]

    private static func forbiddenComponent(_ component: String) -> Bool {
        if blocked.contains(component) || component.hasPrefix("dropbox") ||
            component.hasPrefix("onedrive") || component.hasPrefix("google drive") { return true }
        if let dot = component.lastIndex(of: ".") {
            return packageSuffixes.contains(String(component[component.index(after: dot)...]))
        }
        return false
    }

    private static func forbiddenFile(_ name: String) -> Bool {
        if ["auth.json", "id_rsa", "id_dsa", "id_ed25519", "id_ecdsa", "credentials.json", "token",
            "secret", "key", "manifest", "current", "lock"].contains(name)
            || name.hasSuffix("-wal") || name.hasSuffix("-shm") || name.hasSuffix("-journal") {
            return true
        }
        guard let dot = name.lastIndex(of: ".") else { return false }
        return privateSuffixes.contains(String(name[name.index(after: dot)...]))
    }

    private static func knownCache(_ parts: [String]) -> Bool {
        let roots = [
            ["library", "caches"], ["library", "logs"], [".cache"], [".npm", "_cacache"],
            [".codex", "cache"], [".claude", "cache"], [".gemini", "antigravity", "cache"],
            [".gradle", "caches"], [".cargo", "registry", "cache"]
        ]
        let containers = parts.dropLast()
        guard !containers.dropFirst().contains(where: { $0.hasPrefix(".") || $0 == "library" }) else { return false }
        if roots.contains(where: containers.starts(with:)) { return true }
        if containers.starts(with: ["library", "application support"]), containers.count >= 4 {
            let known = ["cache", "code cache", "gpucache", "cachestorage"]
            if known.contains(parts[3]) { return true }
            for profile in [["google", "chrome", "default"], ["bravesoftware", "brave-browser", "default"],
                            ["microsoft edge", "default"]] {
                let depth = profile.count + 2
                if containers.count > depth, containers.dropFirst(2).starts(with: profile),
                   known.contains(parts[depth]) { return true }
            }
            return false
        }
        return containers.starts(with: ["library", "developer", "xcode", "deriveddata"])
            && containers.count >= 7 && parts[5] == "build" && parts[6] == "intermediates.noindex"
    }

    func match(_ item: MoveCandidate, handles: inout RecoveryHandles, bulk: Bool) throws -> RecoveryTicket {
        try inParent(item.url, error: .changed) { directory, parent in
            func inspect(_ fd: Int32, _ path: String) throws -> RecoveryStamp {
                var s = stat()
                guard fstatat(fd, path, &s, AT_SYMLINK_NOFOLLOW) == 0,
                      UInt64(UInt32(bitPattern: s.st_dev)) == item.device, item.inode == s.st_ino,
                      s.st_ctimespec.tv_sec == item.changedSeconds, s.st_ctimespec.tv_nsec == item.changedNanos,
                      item.allocatedBytes >= 0, item.kind != .file || s.st_blocks * 512 == item.allocatedBytes
                else { throw RecoveryIssue.changed }
                return try RecoveryStamp(s, kind: item.kind)
            }
            let stamp = try inspect(directory, item.url.lastPathComponent)
            try handles.check(item, bulk: bulk)
            // Reopen the full parent without following links after the process
            // query. AT_SYMLINK_NOFOLLOW alone only checks the last component.
            return try inParent(item.url, error: .changed) { current, location in
                guard location == parent, stamp.node.device == parent.device,
                      try inspect(current, item.url.lastPathComponent) == stamp else { throw RecoveryIssue.changed }
                return RecoveryTicket(source: item.url, parent: parent, stamp: stamp)
            }
        }
    }

    func atOriginalLocation(_ ticket: RecoveryTicket) -> Bool {
        (try? inParent(ticket.source, error: .changed) { directory, parent in
            var s = stat()
            return parent == ticket.parent
                && fstatat(directory, ticket.source.lastPathComponent, &s, AT_SYMLINK_NOFOLLOW) == 0
                && (try? RecoveryStamp(s, kind: ticket.stamp.kind)) == ticket.stamp
        }) ?? false
    }

    func receipt(for ticket: RecoveryTicket, destination: URL) throws -> RecoveryReceipt {
        try checkTrash(destination)
        return try inParent(destination, error: .receipt) { fd, directory in
            var s = stat()
            guard fstatat(fd, destination.lastPathComponent, &s, AT_SYMLINK_NOFOLLOW) == 0,
                  try RecoveryStamp(s, kind: ticket.stamp.kind) == ticket.stamp
            else { throw RecoveryIssue.receipt }
            return RecoveryReceipt(original: ticket.source.path, destination: destination.path,
                                   sourceFolder: ticket.parent, bin: directory, stamp: ticket.stamp,
                                   changed: s.st_ctimespec.tv_sec, nanos: s.st_ctimespec.tv_nsec)
        }
    }

    func restore(_ proof: RecoveryReceipt, to original: URL) throws {
        guard original.path == proof.original else { throw RecoveryIssue.receipt }
        try checkPath(original, kind: proof.stamp.kind)
        let source = URL(fileURLWithPath: proof.destination, isDirectory: proof.stamp.kind != .file)
        try checkTrash(source)
        try inParent(original, error: .parent) { to, folder in
            guard folder == proof.sourceFolder else { throw RecoveryIssue.parent }
            try inParent(source, error: .receipt) { from, bin in
                var s = stat()
                guard bin == proof.bin, fstatat(from, source.lastPathComponent, &s, AT_SYMLINK_NOFOLLOW) == 0,
                      s.st_ctimespec.tv_sec == proof.changed, s.st_ctimespec.tv_nsec == proof.nanos,
                      (try? RecoveryStamp(s, kind: proof.stamp.kind)) == proof.stamp else { throw RecoveryIssue.receipt }
                // The kernel arbitrates conflicts even when another process
                // creates the original name just before this rename.
                guard renameatx_np(from, source.lastPathComponent, to, original.lastPathComponent,
                                   UInt32(RENAME_EXCL)) == 0 else {
                    throw errno == EEXIST ? RecoveryIssue.conflict : RecoveryIssue.restore
                }
                guard fstatat(to, original.lastPathComponent, &s, AT_SYMLINK_NOFOLLOW) == 0,
                      (try? RecoveryStamp(s, kind: proof.stamp.kind)) == proof.stamp else { throw RecoveryIssue.receipt }
            }
        }
    }

    private func checkTrash(_ item: URL) throws {
        guard Self.valid(item) else { throw RecoveryIssue.receipt }
        let parent = item.deletingLastPathComponent()
        let expected = bin ?? (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask,
                                                            appropriateFor: parent, create: false))
        guard parent.path == expected?.path else { throw RecoveryIssue.receipt }
    }

    private func inParent<T>(_ url: URL, error: RecoveryIssue, inspect: (Int32, RecoveryNode) throws -> T) throws -> T {
        let fd = open(url.deletingLastPathComponent().path, O_DIRECTORY | O_NOFOLLOW_ANY | O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw error }
        defer { close(fd) }
        var directory = stat()
        var volume = statfs()
        guard fstat(fd, &directory) == 0, directory.st_flags & UInt32(SF_DATALESS) == 0,
              fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
              volume.f_flags & UInt32(MNT_RDONLY) == 0 else { throw error }
        return try inspect(fd, RecoveryNode(directory))
    }
}
