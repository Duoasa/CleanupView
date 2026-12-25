import Foundation

public struct ScanRoot: Encodable, Hashable, Sendable {
    public enum Source: String, Encodable, Sendable {
        case analysis, startupDisk, cache, logs, installers, browser, developer, derived, agent
        case session, models, backups, project, system
    }
    public let path: String
    public let source: Source
    public let optional: Bool
    let categories: [String]?

    public init(_ url: URL, _ source: Source, optional: Bool = false, categories: [String]? = nil) {
        path = url.path
        self.source = source
        self.optional = optional
        self.categories = categories
    }
}

public enum SmartArea: String, CaseIterable, Identifiable, Sendable {
    case apps, browser, logs, installers, development, agents, system, separate
    public var id: Self { self }

    public var title: String {
        switch self {
        case .apps: "应用缓存"
        case .browser: "浏览器和通讯工具"
        case .logs: "日志与崩溃报告"
        case .installers: "旧安装包"
        case .development: "开发工具"
        case .agents: "AI 工具"
        case .system: "系统缓存和日志"
        case .separate: "备份和本地模型"
        }
    }
    public var detail: String {
        switch self {
        case .apps: "用户缓存目录中的临时文件"
        case .browser: "检查常见应用的独立缓存，保留登录和离线数据"
        case .logs: "建议清理 30 天前的日志"
        case .installers: "桌面和下载顶层 14 天前的 DMG、PKG"
        case .development: "Xcode 中间产物、npm、Cargo、Gradle 等"
        case .agents: "Codex、Claude、Antigravity 等，保留会话"
        case .system: "只统计共享目录，不修改系统文件"
        case .separate: "只统计本地 iOS 备份、模型和常见虚拟机目录"
        }
    }
    public var symbol: String {
        switch self {
        case .apps: "square.stack.3d.up"
        case .browser: "globe"
        case .logs: "doc.text"
        case .installers: "shippingbox"
        case .development: "hammer"
        case .agents: "sparkles"
        case .system: "gearshape"
        case .separate: "externaldrive"
        }
    }
    public static let defaults: Set<Self> = [.apps, .browser, .logs, .installers, .development, .agents]
}

/// A startup scan always has one root. The system supplies the current home,
/// which is used only to narrow manual selection within that root.
public struct StartupDisk: Sendable {
    public static let current = StartupDisk(root: URL(fileURLWithPath: "/", isDirectory: true),
                                             home: FileManager.default.homeDirectoryForCurrentUser)
    let root: URL
    let home: URL
    public var isSystemDisk: Bool { root.path == "/" }

    public func plan(pins: [String] = []) -> ScanPlan {
        ScanPlan(startup: self, pins: pins)
    }
}

public struct ScanPlan: Sendable {
    public let roots: [ScanRoot]
    public let pins: [String]
    public let active: [String]
    let home: String?

    public init(roots: [ScanRoot], pins: [String] = [], active: [String] = []) {
        self.roots = roots
        self.pins = pins
        self.active = active
        home = nil
    }

    fileprivate init(startup: StartupDisk, pins: [String]) {
        roots = [ScanRoot(startup.root, .startupDisk)]
        self.pins = pins
        active = []
        home = startup.home.path
    }

    public static func smart(areas: Set<SmartArea>, projects: [URL], pins: [String], active: [String],
                             home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Self {
        var roots: [ScanRoot] = []
        func include(_ source: ScanRoot.Source, _ paths: [String]) {
            for path in paths {
                roots.append(ScanRoot(home.appendingPathComponent(path, isDirectory: true), source, optional: true))
            }
        }
        let cacheAreas: [(SmartArea, String)] = [(.apps, "cache"), (.browser, "browser"),
                                                  (.development, "developer"), (.agents, "agent")]
        let categories = cacheAreas.compactMap { areas.contains($0.0) ? $0.1 : nil }
        if !categories.isEmpty {
            roots.append(ScanRoot(home.appendingPathComponent("Library/Caches", isDirectory: true),
                                  .cache, optional: true, categories: categories))
        }
        if areas.contains(.logs) { include(.logs, ["Library/Logs"]) }
        if areas.contains(.installers) { include(.installers, ["Downloads", "Desktop"]) }
        if areas.contains(.development) {
            include(.derived, ["Library/Developer/Xcode/DerivedData"])
            include(.developer, [".cache", ".npm/_cacache", ".cargo/registry/cache", ".gradle/caches"])
        }
        let cacheNames = ["Cache", "Code Cache", "GPUCache"]
        if areas.contains(.browser) {
            for app in ["Google/Chrome/Default", "Microsoft Edge/Default", "BraveSoftware/Brave-Browser/Default",
                        "Slack", "discord", "zoom.us", "Spotify", "Figma", "Notion", "Code"] {
                include(.browser, cacheNames.map { "Library/Application Support/\(app)/\($0)" })
            }
        }
        if areas.contains(.agents) {
            for app in ["Codex", "Claude", "Antigravity", "Cursor", "ChatGPT", "Windsurf"] {
                include(.agent, cacheNames.map { "Library/Application Support/\(app)/\($0)" })
            }
            include(.agent, [".codex/cache", ".claude/cache", ".gemini/antigravity/cache"])
            include(.session, [".codex/sessions", ".codex/archived_sessions", ".claude/projects",
                               ".gemini/antigravity/conversations", ".codex/worktrees"])
        }
        if areas.contains(.separate) {
            include(.backups, ["Library/Application Support/MobileSync/Backup", "Parallels", "Virtual Machines.localized"])
            include(.models, [".ollama/models", ".lmstudio/models"])
        }
        if areas.contains(.system) {
            roots += ["/Library/Caches", "/Library/Logs"].map {
                ScanRoot(URL(fileURLWithPath: $0, isDirectory: true), .system, optional: true)
            }
        }
        roots += projects.map { ScanRoot($0, .project) }
        return Self(roots: roots, pins: pins, active: active)
    }
}

public struct DiskUsage: Codable, Sendable, Hashable {
    public var allocated: Int64 = 0
    public var files: Int = 0
    public var logical: Int64 = 0
    public init() {}
}

public struct ScanPulse: Decodable, Sendable {
    public struct Highlight: Sendable, Decodable {
        public let name: String
        public let bytes: Int64
        public init(from decoder: Decoder) throws {
            var row = try decoder.unkeyedContainer()
            name = try row.decode(String.self)
            bytes = try row.decode(Int64.self)
        }
    }

    public let totals: DiskUsage
    public let directories: Int
    public let failures: Int
    public let placeholders: Int
    public let links: Int
    public let duplicates: Int
    public let mounts: Int
    public let omitted: Int
    public let current: String?
    public let completed: Bool
    public let indexing: Bool
    public let groups: [String: DiskUsage]
    public let largest: [Highlight]
    public let live: StartupFrame?
    public let incremental: Bool?
    public let refreshed: Int?
    public internal(set) var reusedFiles: Int? = nil
    public let spaceReady: Bool?
    public let detailUnavailable: Bool?
    public internal(set) var persisted: Bool?
    public var partial: Bool { failures + placeholders + mounts > 0 }
}
