import Foundation

public struct IndexedItem: Identifiable, Hashable, Sendable {
    public let id: Int64
    public let name: String
    public let url: URL
    public let isFolder: Bool
    public let last: Int64
    public let allocated: Int64
    public let logical: Int64
    public let count: Int
    public let modified: Date
    public let accessed: Date
    public let category: String
    public let policy: Int
    public let reason: String
    public let partial: Bool
    public let picked: Bool
    public var selectable: Bool { !isFolder && policy > 0 }
    public var canBrowse: Bool { isFolder && reason != "denied" && reason != "unavailable" }
    public var explanation: String {
        switch reason {
        case "manual": "由你判断是否保留"
        case "pinned": "已加入保留列表"
        case "running": "相关应用正在运行"
        case "protected": "系统、个人资料或受保护项目"
        case "denied": "没有权限读取此文件夹，内部文件未计入统计。"
        case "unavailable": "扫描时无法打开此文件夹，内部文件未计入统计。"
        case "shared": "存在多个硬链接"
        case "separate": "需在原应用或项目中管理"
        case "recent": "最近 24 小时有变动"
        case "installer": "两周前的安装包，确认不再需要后再移除"
        case "oldLog": "30 天前的日志"
        case "log": "近期日志可能用于排查问题"
        case "rebuild": "可能需要重新构建或下载"
        case "oldCache": "14 天前的临时缓存"
        case "cache": "移除后可能需要重新加载"
        case "unknown": "无法确认用途"
        default: ""
        }
    }
}

public struct IndexGroup: Identifiable, Sendable {
    public let id: String
    public let total: Int64
    public let available: Int64
    public let files: Int
    public let eligibleFiles: Int
    public let selectedFiles: Int
    public let selectedBytes: Int64
}

public struct SelectionTotal: Equatable, Sendable {
    public let count: Int
    public let bytes: Int64
    public static let empty = Self(count: 0, bytes: 0)
}

public struct InventoryQuery: Equatable, Sendable {
    public enum Mode: String, CaseIterable, Sendable {
        case folder = "文件夹"
        case largest = "大文件"
        case old = "长期未用"
        case files = "所有文件"
        case selected = "已选"
    }
    public enum Filter: String, CaseIterable, Sendable {
        case all = "全部"
        case eligible = "可选"
        case suggested = "建议"
        case locked = "受保护"
    }
    public enum Ordering: String, CaseIterable, Sendable {
        case size = "占用空间"
        case name = "名称"
        case recent = "最近修改"
        case oldest = "最早修改"
    }
    public var mode: Mode = .folder
    public var category: String?
    public var folder: IndexedItem?
    public var search: String = ""
    public var filter: Filter = .all
    public var sort: Ordering = .size
    public var minimumBytes: Int64 = 100_000_000
    public var days: Int = 365
    public var page: Int = 0
    public init() {}
}

public struct InventoryPage: Sendable {
    public let items: [IndexedItem]
    public let hasNext: Bool
    public static let empty = Self(items: [], hasNext: false)
    public static let pageSize = 100
}

public struct ScanIssue: Identifiable, Sendable {
    public let id: Int64
    public let path: String
    public let code: Int32
    public var reason: String {
        switch code {
        case EACCES, EPERM: "没有读取权限"
        case ENOENT, ESTALE: "位置已变化"
        case ELOOP: "符号链接或路径过深"
        case ENOTSUP: "不支持网络卷"
        default: "无法读取（\(code)）"
        }
    }
}
