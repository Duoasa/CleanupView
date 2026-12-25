import Foundation

/// A small, session-only comparison of direct children. Only compare a complete
/// folder with the same path and device/inode. No scan path is persisted.
public struct FolderSnapshot: Sendable {
    struct Item: Sendable {
        let key: String
        let bytes: Int64
        let name: String
    }
    let identity: String
    let items: [Item]
    public let bytes: Int64
    public let date: Date

    public func changes(from older: Self?) -> FolderChanges? {
        guard let older, identity == older.identity else { return nil }
        let known = Dictionary(older.items.map { ($0.key, $0.bytes) }, uniquingKeysWith: max)
        var delta = [String:Int64]()
        for item in items {
            guard let prior = known[item.key], prior != item.bytes else { continue }
            delta[item.name] = item.bytes - prior
        }
        return FolderChanges(total: bytes - older.bytes, byName: delta, since: older.date)
    }
}

public struct FolderChanges: Sendable {
    public let total: Int64
    public let byName: [String:Int64]
    public let since: Date
}

public extension IndexedItem {
    var folderNote: String? {
        guard isFolder else { return nil }
        switch name.lowercased() {
        case "system/volumes/data": return "数据卷中没有映射到主目录树的内容，已排除重复路径"
        case ".git": return "本地版本历史和未推送的提交"
        case "node_modules": return "项目依赖，重新安装需要匹配的包管理器和锁文件"
        case "deriveddata": return "Xcode 构建、索引和调试数据"
        case ".build", "target", ".next": return "可能包含构建产物，先确认可以重新生成"
        case ".venv": return "项目的 Python 环境，可能包含本地安装的包"
        case ".codex", ".claude", ".gemini": return "含会话、配置和工作区，需在原工具中管理"
        case "worktrees", ".worktrees": return "独立的工作副本，可能含尚未提交的修改"
        case "mobile documents","cloudstorage": return "云端同步目录，移除可能影响其他设备"
        case "library": return "应用与系统数据，请通过智能清理检查缓存"
        case "application support": return "可能含账户、历史记录和个人数据"
        case "containers", "group containers": return "应用容器，部分数据由多个应用共用"
        case "caches": return "应用缓存可能含离线数据，请先退出对应应用"
        case "mobilesync": return "包含本机保存的移动设备备份"
        case "models", ".ollama": return "模型文件可能共用数据块，请通过原工具管理"
        case "archives": return "可能包含无法重建的归档与签名产物"
        case ".trash": return "废纸篓中的文件仍占用磁盘空间"
        case "coresimulator": return "模拟设备、应用和测试数据"
        default:
            return name.hasSuffix(".app") ? "应用包，请在软件卸载中管理" : nil
        }
    }
}
