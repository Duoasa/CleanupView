import CleanupKit
import Foundation
import Observation

enum MaintenanceSection: String, CaseIterable {
    case repairs = "系统维护"
    case consumers = "应用占用"
    case startup = "登录与后台"
}

extension SystemRepair {
    var title: String {
        switch self {
        case .quickLook: "重载快速查看"
        case .thumbnails: "重置缩略图缓存"
        case .inputMenu: "重启输入法菜单"
        case .spotlight: "重启聚焦搜索"
        case .notifications: "重启通知中心"
        case .dock: "重启程序坞"
        }
    }

    var hint: String {
        switch self {
        case .quickLook: "按空格键无法预览文件时使用。"
        case .thumbnails: "修复预览图异常。下次浏览时会重新生成缩略图。"
        case .inputMenu: "切换输入法卡顿时使用。请先完成正在输入的文字。"
        case .spotlight: "修复搜索面板无响应。不会重建文件索引。"
        case .notifications: "修复通知中心卡顿。请先发送或保存正在编辑的回复。"
        case .dock: "修复图标显示或拖放异常。程序坞会短暂消失。"
        }
    }
}

enum MaintenanceConfirmation {
    case batch([SystemRepair])
    case quit(ApplicationLoad)

    var title: String {
        switch self {
        case .batch(let items): "运行 \(items.count) 项维护任务？"
        case .quit(let app): "退出“\(app.name)”？"
        }
    }

    var message: String {
        switch self {
        case .batch(let items):
            items.map(\.title).joined(separator: "、") + "。请先完成输入、回复和拖放操作。"
        case .quit(let app):
            "请先保存工作并确认后台任务。应用可以拒绝退出或要求存储文稿。\n\n\(app.location.path)\nPID \(app.id)"
        }
    }
}

@MainActor @Observable
final class MaintenanceModel {
    var section: MaintenanceSection = .repairs
    var selected = Set<SystemRepair>()
    var startupFilter = ""
    private(set) var readings: MaintenanceReadings?
    private(set) var startup: StartupInventory?
    private(set) var results: [SystemRepair: MaintenanceOutcome] = [:]
    private(set) var lastExit: String?
    private(set) var inProgress: String?
    private(set) var readToken: UUID?
    private(set) var refreshID = UUID()
    @ObservationIgnored private var work: Task<Void, Never>?
    private let probe = MaintenanceProbe()
    private let service = MaintenanceService()

    var isReading: Bool { readToken != nil }
    var orderedSelection: [SystemRepair] { SystemRepair.allCases.filter(selected.contains) }

    var summary: String {
        if let inProgress { return inProgress }
        if !selected.isEmpty { return "已选 \(selected.count) 项" }
        if results.isEmpty { return "按需选择维护任务" }
        let completed = results.values.filter { $0.status == .complete }.count
        let skipped = results.values.filter { $0.status == .skipped }.count
        let remaining = results.count - completed - skipped
        return ["完成 \(completed) 项", skipped > 0 ? "跳过 \(skipped) 项" : nil,
                remaining > 0 ? "需检查 \(remaining) 项" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    func refresh() { refreshID = UUID() }

    // Called by SwiftUI's .task. A change of section or window automatically cancels the read.
    func read() async {
        let token = UUID()
        readToken = token
        defer { if readToken == token { readToken = nil } }
        let page = section
        if page == .startup {
            if let result = try? await probe.startupItems(), !Task.isCancelled, readToken == token, section == page {
                startup = result
            }
        } else if let result = try? await probe.refresh(includingApplications: page == .consumers),
                  !Task.isCancelled, readToken == token, section == page {
            readings = result
        }
    }

    func stop() { work?.cancel() }

    func perform(_ plan: MaintenanceConfirmation, workspace: Workspace) {
        guard work == nil, workspace.beginOperation() else { return }
        work = Task {
            defer {
                inProgress = nil
                work = nil
                workspace.endOperation()
                refresh()
            }
            switch plan {
            case .batch(let jobs):
                results.removeAll()
                selected.removeAll()
                for (index, job) in jobs.enumerated() {
                    inProgress = "\(job.title) · \(index + 1)/\(jobs.count)"
                    results[job] = await service.perform(.repair(job))
                }
            case .quit(let app):
                inProgress = "正在等待“\(app.name)”退出"
                lastExit = nil
                let outcome = await service.perform(.quit(app))
                lastExit = "\(app.name) · \(outcome.detail)"
            }
        }
    }
}
