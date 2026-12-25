import Foundation
import SwiftUI
import CleanupKit

func diskSize(_ bytes: Int64) -> String {
    bytes == 0 ? "0 B" : bytes.formatted(.byteCount(style: .file, includesActualByteCount: false))
}

extension String {
    var shortPath: String { (self as NSString).abbreviatingWithTildeInPath }
    var groupName: String {
        switch self {
        case "cache": "应用缓存"
        case "browser": "浏览器和通讯工具"
        case "logs": "日志与崩溃报告"
        case "installers": "旧安装包"
        case "developer": "开发工具"
        case "agent": "AI 工具缓存"
        case "sessions": "会话与工作树"
        case "models": "本地模型"
        case "backups": "备份与虚拟机"
        case "projects": "项目构建和依赖"
        case "system": "系统缓存和日志"
        default: "文件"
        }
    }
    var groupSymbol: String {
        switch self {
        case "cache": "square.stack.3d.up"
        case "browser": "globe"
        case "logs": "doc.text"
        case "installers": "shippingbox"
        case "developer": "hammer"
        case "agent": "sparkles"
        case "sessions": "bubble.left.and.bubble.right"
        case "models": "cpu"
        case "backups": "externaldrive"
        case "projects": "folder.badge.gearshape"
        case "system": "gearshape"
        default: "doc"
        }
    }
}
