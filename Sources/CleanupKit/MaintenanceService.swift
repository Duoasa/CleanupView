import AppKit
import Foundation

public enum SystemRepair: CaseIterable, Sendable, Hashable {
    case quickLook, thumbnails, inputMenu, spotlight, notifications, dock

    var target: RepairTarget {
        switch self {
        case .quickLook: .preview(.reload)
        case .thumbnails: .preview(.resetThumbnails)
        case .inputMenu: .component(.init(binary: "TextInputMenuAgent", identifier: "com.apple.TextInputMenuAgent"))
        case .spotlight: .component(.init(binary: "Spotlight", identifier: "com.apple.Spotlight"))
        case .notifications: .component(.init(binary: "NotificationCenter", identifier: "com.apple.notificationcenterui"))
        case .dock: .component(.init(binary: "Dock", identifier: "com.apple.dock"))
        }
    }
}

enum RepairTarget {
    case component(SystemComponent)
    case preview(PreviewCommand)
}

enum PreviewCommand: Sendable {
    case reload, resetThumbnails

    var arguments: [String] {
        switch self {
        case .reload: ["-r"]
        case .resetThumbnails: ["-r", "cache"]
        }
    }
}

struct SystemComponent: Sendable {
    let binary: String
    let identifier: String

    func matches(_ app: ApplicationInstance) -> Bool {
        let directory = "/System/Library/CoreServices/\(binary).app"
        return app.pid > 1 && app.birth > 0 && app.identifier == identifier && app.bundle.path == directory
            && app.executable.path == directory + "/Contents/MacOS/" + binary
    }
}

public enum MaintenanceIntent: Sendable {
    case repair(SystemRepair)
    case quit(ApplicationLoad)
}

public struct MaintenanceOutcome: Equatable, Sendable {
    public enum Status: Sendable { case complete, skipped, failed, unconfirmed }
    public let status: Status
    public let detail: String

    init(_ status: Status, _ detail: String) {
        self.status = status
        self.detail = detail
    }
}

struct MaintenanceSession: Sendable {
    let normalAccount: Bool
    let thermal: ProcessInfo.ThermalState
    let home: URL
    let ownPID: pid_t
    let ownIdentifier: String?
}

protocol PreviewInvocation: Sendable {
    var exitCode: Int32? { get }
    func stop()
}

protocol MaintenanceClient: Sendable {
    var session: MaintenanceSession { get }
    func runPreview(_ command: PreviewCommand) throws -> any PreviewInvocation
    func instances(identifier: String) -> [ApplicationInstance]
    func requestExit(_ expected: ApplicationInstance) -> (@Sendable () -> Bool)?
}

/// Jobs are finite and serialized. A successful request and a verified effect are reported separately.
public actor MaintenanceService {
    private let client: any MaintenanceClient
    private let timeout: Duration
    private var occupied = false

    public init() {
        self.init(client: LocalMaintenanceClient(), timeout: .seconds(10))
    }

    init(client: any MaintenanceClient, timeout: Duration) {
        self.client = client
        self.timeout = timeout
    }

    public func perform(_ intent: MaintenanceIntent) async -> MaintenanceOutcome {
        guard !occupied else { return .init(.skipped, "请等待当前任务结束。") }
        occupied = true
        defer { occupied = false }
        let session = client.session
        guard session.normalAccount else { return .init(.skipped, "请用当前登录的普通用户运行。") }
        guard !Task.isCancelled else { return .init(.skipped, "已取消。") }
        switch intent {
        case .quit(let app):
            let key = app.instance
            if let reason = app.protection ?? key.protection(selfPID: session.ownPID, ownID: session.ownIdentifier,
                                                            home: session.home) {
                return .init(.skipped, reason)
            }
            return await exit(key, replacement: nil)
        case .repair(let repair):
            guard session.thermal != .critical else { return .init(.skipped, "Mac 温度过高，待降温后再试。") }
            switch repair.target {
            case .preview(let command):
                return await updatePreviews(command)
            case .component(let target):
                let active = client.instances(identifier: target.identifier)
                guard active.count == 1, let current = active.first, target.matches(current) else {
                    return .init(.skipped, "组件尚未运行，或无法确认唯一的系统实例。")
                }
                return await exit(current, replacement: target)
            }
        }
    }

    private func updatePreviews(_ command: PreviewCommand) async -> MaintenanceOutcome {
        guard !Task.isCancelled else { return .init(.skipped, "已取消。") }
        let invocation: any PreviewInvocation
        do { invocation = try client.runPreview(command) }
        catch { return .init(.failed, "无法启动系统的快速查看工具。") }
        let until = ContinuousClock.now.advanced(by: timeout)
        while true {
            if let code = invocation.exitCode {
                guard code == 0 else { return .init(.failed, "快速查看工具返回错误码 \(code)。") }
                return .init(.complete, command == .reload ? "已重载快速查看。" : "已重置缩略图缓存，缩略图将按需生成。")
            }
            guard !Task.isCancelled, ContinuousClock.now < until else {
                invocation.stop()
                return .init(.unconfirmed, Task.isCancelled ? "已停止等待，操作可能已生效。" : "工具响应超时，无法确认结果。")
            }
            try? await Task.sleep(for: .milliseconds(120))
        }
    }

    private func exit(_ key: ApplicationInstance, replacement: SystemComponent?) async -> MaintenanceOutcome {
        guard !Task.isCancelled else { return .init(.skipped, "已取消。") }
        guard let didExit = client.requestExit(key) else {
            return .init(.skipped, "进程已变化或未接受退出请求，请刷新后再试。")
        }
        let until = ContinuousClock.now.advanced(by: timeout)
        repeat {
            if didExit() {
                guard let replacement else { return .init(.complete, "应用已正常退出。") }
                let instances = client.instances(identifier: replacement.identifier)
                if instances.count == 1, let fresh = instances.first, replacement.matches(fresh),
                   fresh.birth > key.birth {
                    return .init(.complete, "系统已重新启动组件。")
                }
            }
            guard !Task.isCancelled, ContinuousClock.now < until else { break }
            try? await Task.sleep(for: .milliseconds(160))
        } while !Task.isCancelled
        if Task.isCancelled { return .init(.unconfirmed, "已停止等待，退出请求已发送。") }
        return .init(.unconfirmed, replacement == nil ? "尚未确认退出，请检查应用是否在等待存储文稿。" : "尚未确认组件重新启动，请检查其状态。")
    }
}

private struct LocalMaintenanceClient: MaintenanceClient {
    var session: MaintenanceSession {
        MaintenanceSession(normalAccount: getuid() != 0 && getuid() == geteuid(),
                           thermal: ProcessInfo.processInfo.thermalState,
                           home: FileManager.default.homeDirectoryForCurrentUser,
                           ownPID: getpid(), ownIdentifier: Bundle.main.bundleIdentifier)
    }

    func instances(identifier: String) -> [ApplicationInstance] {
        NSRunningApplication.runningApplications(withBundleIdentifier: identifier).compactMap { app in
            guard let sample = AppMeasurement.read(pid: app.processIdentifier) else { return nil }
            return ApplicationInstance(app, sample: sample)
        }
    }

    func requestExit(_ expected: ApplicationInstance) -> (@Sendable () -> Bool)? {
        // Re-resolve owner, process birth, exact bundle, identifier, policy and executable.
        // The returned closure retains this AppKit instance even if macOS subsequently reuses its PID.
        guard let app = NSRunningApplication(processIdentifier: expected.pid),
              let current = AppMeasurement.read(pid: expected.pid),
              ApplicationInstance(app, sample: current) == expected,
              !Task.isCancelled, app.terminate() else { return nil }
        return { app.isTerminated }
    }

    func runPreview(_ command: PreviewCommand) throws -> any PreviewInvocation {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/qlmanage")
        process.arguments = command.arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return Child(process: process)
    }

    private struct Child: PreviewInvocation {
        let process: Process
        var exitCode: Int32? {
            guard !process.isRunning else { return nil }
            return process.terminationReason == .exit ? process.terminationStatus : -1
        }

        func stop() {
            if process.isRunning { process.terminate() }
        }
    }
}
