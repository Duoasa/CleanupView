import Darwin
import Foundation

enum SoftwarePolicy {
    static func isComponent(_ value: String) -> Bool {
        !["", ".", ".."].contains(value) && !value.contains("/") &&
        value.utf8.count <= 255 && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// Never turn a display name, publisher name, or arbitrary Info.plist string
    /// into a cleanup path. Even a valid identifier is only a lookup key.
    static func identifier(_ value: String?) -> String? {
        guard let value, value.utf8.count <= 200 else { return nil }
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count >= 2, components.allSatisfy({ part in
            !part.isEmpty && part.utf8.allSatisfy { byte in
                (65...90).contains(byte) || (97...122).contains(byte) ||
                (48...57).contains(byte) || byte == 45 || byte == 95
            }
        }) else { return nil }
        return value
    }

    static func restriction(for url: URL, identifier: String?, folder: SoftwareFolder,
                            metadata: SoftwareFolder.Metadata?, writable: Bool) -> String? {
        let key = identifier?.lowercased() ?? ""
        if key == Bundle.main.bundleIdentifier?.lowercased() || key.hasPrefix("com.cleanupview.") ||
            url.path == Bundle.main.bundleURL.path || url.lastPathComponent.lowercased() == "cleanupview.app" {
            return "CleanupView 自身受保护"
        }
        if key.hasPrefix("com.apple.") || key == "com.apple" || key.hasPrefix("group.") ||
            key.hasPrefix("system.") || key.hasPrefix("apple.") {
            return "系统或共享标识受保护"
        }
        guard getuid() != 0, geteuid() == getuid(), folder.node.owner == getuid(),
              !folder.node.isLocked, writable else { return "应用受保护或没有移除权限" }
        guard identifier != nil, let metadata, metadata.dictionary["CFBundlePackageType"] as? String == "APPL",
              metadata.executable != nil else { return "无法确认应用身份" }
        if metadata.hasService || metadata.dictionary["SMPrivilegedExecutables"] != nil {
            return "包含系统服务，请使用官方卸载程序"
        }
        return nil
    }

    // A single unrecognised leaf or shared link protects the entire directory.
    // Preserve offline browser content and authentication databases explicitly.
    private static let protectedNames: Set<String> = [
        "service worker", "cache_storage", "cachestorage", "indexeddb", "webstorage",
        "local storage", "session storage", "extensions", "history", "cookies", "login data",
        "keychains", "keys", "secrets", "credentials", "models", "attachments", "sessions",
        "messages", "conversations", "documents", "downloads", "backups", "cloudstorage",
        "profiles", "user data", "workspace", "worktrees", "saved", "drafts", "media"
    ]

    static func isDisposable(_ label: String, node: SoftwareNode) -> Bool {
        let name = label.lowercased()
        guard node.owner == getuid(), !node.isLocked, !node.isLink, !protectedNames.contains(name) else { return false }
        if name == ".ds_store" { return node.isFile && node.links == 1 }
        guard !name.hasPrefix("."), !name.contains("token"), !name.contains("password"),
              !name.contains("credential") else { return false }
        if node.isDirectory { return !name.contains(".") || name.hasSuffix(".cache") }
        guard node.isFile, node.links == 1 else { return false }
        if let dot = name.lastIndex(of: ".") {
            let suffix = name[name.index(after: dot)...]
            if ["tmp", "cache", "cached", "log", "xcactivitylog"].contains(suffix) { return true }
            return name[..<dot].hasSuffix(".log") && (1...4).contains(suffix.count) && suffix.allSatisfy(\.isNumber)
        }
        // Browser cache indices, generated block files and hashed entries.
        if ["index", "the-real-index", "data_0", "data_1", "data_2", "data_3"].contains(name) { return true }
        let key = name.hasPrefix("f_") ? name.dropFirst(2) : name[...]
        guard key.count >= 6 else { return false }
        let parts = key.split(separator: "_", omittingEmptySubsequences: false)
        return parts.count <= 2 && (parts.first?.count ?? 0) >= 6 &&
            parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isHexDigit) }
    }
}

public enum SoftwareDataKind: String, CaseIterable, Sendable {
    case cache = "缓存"
    case logs = "日志"
    case cacheFile = "缓存文件"
    case logFile = "日志文件"
    case settings = "偏好设置"
    case support = "应用支持"
    case savedState = "窗口状态"
    case web = "网站数据"
    case http = "网络存储"
    case agent = "后台服务"
    case cookies = "Cookie"
    case scripts = "应用脚本"
    case container = "应用容器"
    case sharedContainer = "共享容器"
    case systemAgent = "系统启动项"
    case daemon = "守护进程"
    case helper = "特权辅助程序"
    case systemSupport = "共享支持文件"
    case systemSettings = "系统级设置"

    var folder: String {
        switch self {
        case .cache, .cacheFile: "Caches"
        case .logs, .logFile: "Logs"
        case .settings, .systemSettings: "Preferences"
        case .support, .systemSupport: "Application Support"
        case .savedState: "Saved Application State"
        case .web: "WebKit"
        case .http: "HTTPStorages"
        case .agent, .systemAgent: "LaunchAgents"
        case .cookies: "Cookies"
        case .scripts: "Application Scripts"
        case .container: "Containers"
        case .sharedContainer: "Group Containers"
        case .daemon: "LaunchDaemons"
        case .helper: "PrivilegedHelperTools"
        }
    }

    func filename(_ id: String) -> String {
        switch self {
        case .settings, .agent, .systemSettings, .systemAgent, .daemon: id + ".plist"
        case .cacheFile: id + ".cache"
        case .logFile: id + ".log"
        case .cookies: id + ".binarycookies"
        case .sharedContainer: "group." + id
        case .savedState: id + ".savedState"
        default: id
        }
    }

    var individualFile: Bool { self == .cacheFile || self == .logFile }
    var removable: Bool { self == .cache || self == .logs || individualFile }
    var system: Bool { [.systemAgent, .daemon, .helper, .systemSupport, .systemSettings].contains(self) }
    var additional: Bool { system || [.cookies, .scripts, .container, .sharedContainer].contains(self) }
    var note: String {
        if system || self == .sharedContainer { return "系统或共享项目" }
        if self == .agent || self == .scripts { return "需单独管理" }
        return "可能含有设置或个人资料"
    }
}
