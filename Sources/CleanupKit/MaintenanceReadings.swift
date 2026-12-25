import AppKit
import Darwin
import Foundation

/// A single measurement window. No subscriptions, shared counters or timer live beyond refresh().
public struct MaintenanceReadings: Sendable {
    public enum Pressure: UInt32, Sendable {
        case normal = 1, warning = 2, critical = 4
    }

    public let measuredAt: Date
    public let cpuPercent: Double?
    public let pressure: Pressure?
    public let swapUsed: UInt64?
    public let thermal: ProcessInfo.ThermalState
    public let apps: [ApplicationLoad]
    public let unreadable: Int
}

public struct ApplicationLoad: Sendable, Identifiable {
    public var id: pid_t { instance.pid }
    public var location: URL { instance.bundle }
    public let name: String
    public let footprint: UInt64
    public let cpuPercent: Double?
    public let helperCount: Int
    public let protection: String?
    // An action must resolve this exact process instance again, not just look up its PID.
    let instance: ApplicationInstance
}

struct ApplicationInstance: Equatable, Sendable {
    let pid: pid_t
    let birth: UInt64
    let bundle: URL
    let executable: URL
    let identifier: String
    let regular: Bool

    init(pid: pid_t, birth: UInt64, bundle: URL, executable: URL, identifier: String, regular: Bool) {
        self.pid = pid
        self.birth = birth
        self.bundle = bundle
        self.executable = executable
        self.identifier = identifier
        self.regular = regular
    }

    init?(_ app: NSRunningApplication, sample: AppMeasurement) {
        guard let bundle = app.bundleURL, let executable = app.executableURL, let identifier = app.bundleIdentifier,
              !identifier.isEmpty, !app.isTerminated, app.processIdentifier == sample.pid,
              sample.birth > 0, sample.pid > 1 else { return nil }
        self.init(pid: sample.pid, birth: sample.birth, bundle: bundle, executable: executable,
                  identifier: identifier, regular: app.activationPolicy == .regular)
    }

    func protection(selfPID: pid_t, ownID: String?, home: URL) -> String? {
        let key = identifier.lowercased()
        if selfPID == pid || key == ownID?.lowercased() || bundle.lastPathComponent.lowercased() == "cleanupview.app" {
            return "CleanupView 正在运行"
        }
        guard pid > 1, birth > 0, regular, !key.isEmpty, !key.hasPrefix("com.apple.") else {
            return "系统或后台应用受保护"
        }
        let prefix = ["/Applications/", home.appending(path: "Applications").path + "/"]
        guard bundle.isFileURL, executable.isFileURL, !bundle.pathComponents.contains(".."),
              !executable.pathComponents.contains(".."), bundle.pathExtension == "app",
              !bundle.path.contains(".app/"), prefix.contains(where: bundle.path.hasPrefix),
              executable.path.hasPrefix(bundle.path + "/Contents/MacOS/") else {
            return "请在应用内退出"
        }
        let sensitive = ["antivirus", "security", "endpoint", "defender", "crowdstrike", "malwarebytes", "sentinelone",
                         "vpn", "tailscale", "wireguard", "teamviewer", "anydesk", "screenconnect", "remotedesktop"]
        if sensitive.contains(where: key.contains) { return "请在应用内确认连接或防护状态" }
        return nil
    }
}

struct HostMeasurement: Sendable {
    let user, system, idle, nice: UInt32

    func percent(since old: Self) -> Double? {
        // The kernel exports four independent wrapping 32-bit counters.
        let active = UInt64(user &- old.user) + UInt64(system &- old.system) + UInt64(nice &- old.nice)
        let total = active + UInt64(idle &- old.idle)
        return total > 0 ? Double(active) * 100 / Double(total) : nil
    }

    static func read() -> Self? {
        let port = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, port) }
        var load = host_cpu_load_info()
        let count = MemoryLayout.size(ofValue: load) / MemoryLayout<integer_t>.stride
        var length = mach_msg_type_number_t(count)
        let status = withUnsafeMutablePointer(to: &load) { buffer in
            buffer.withMemoryRebound(to: integer_t.self, capacity: count) {
                host_statistics(port, HOST_CPU_LOAD_INFO, $0, &length)
            }
        }
        guard status == KERN_SUCCESS, length == count else { return nil }
        let ticks = load.cpu_ticks
        return Self(user: ticks.0, system: ticks.1, idle: ticks.2, nice: ticks.3)
    }
}

struct AppMeasurement: Sendable {
    let pid: pid_t
    let birth: UInt64
    let cpu: UInt64
    let when: UInt64
    let footprint: UInt64

    func percent(since old: Self) -> Double? {
        guard pid == old.pid, birth == old.birth, when > old.when, cpu >= old.cpu else { return nil }
        // Both clocks are Mach absolute ticks. One busy core is 100%.
        return Double(cpu - old.cpu) * 100 / Double(when - old.when)
    }

    static func read(pid: pid_t) -> Self? {
        guard pid > 1 else { return nil }
        var owner = proc_bsdshortinfo()
        let count = Int32(MemoryLayout.size(ofValue: owner))
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &owner, count) == count,
              owner.pbsi_uid == getuid(), owner.pbsi_ruid == getuid() else { return nil }
        var usage = rusage_info_v0()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V0, $0) }
        }
        guard status == 0, usage.ri_proc_start_abstime != 0, usage.ri_proc_exit_abstime == 0 else { return nil }
        return Self(pid: pid, birth: usage.ri_proc_start_abstime, cpu: usage.ri_user_time + usage.ri_system_time,
                    when: mach_absolute_time(), footprint: usage.ri_phys_footprint)
    }
}

struct MeasuredApplication: Sendable {
    let instance: ApplicationInstance
    let name: String
    let footprint: UInt64
    let cpu: Double?

    /// Only attribute helpers living in an unambiguous parent bundle. Never infer ownership from a name.
    static func group(_ readings: [Self], selfPID: pid_t, ownID: String?, home: URL) -> [ApplicationLoad] {
        let visible = readings.filter(\.instance.regular)
        let parents = Dictionary(grouping: visible) { $0.instance.bundle.path }
        var children = [pid_t: [Self]]()
        for item in readings where !item.instance.regular {
            let path = item.instance.executable.path
            guard let boundary = path.range(of: ".app/Contents/"),
                  let parent = parents[String(path[..<boundary.lowerBound]) + ".app"], parent.count == 1 else { continue }
            children[parent[0].instance.pid, default: []].append(item)
        }
        return visible.map { app in
            let key = app.instance
            let nested = children[key.pid, default: []]
            let total = nested.reduce(app.footprint) { $0 + $1.footprint }
            let cpu = nested.reduce(app.cpu) { sum, helper -> Double? in
                guard let sum, let amount = helper.cpu else { return nil }
                return sum + amount
            }
            return ApplicationLoad(name: app.name, footprint: total, cpuPercent: cpu, helperCount: nested.count,
                                   protection: key.protection(selfPID: selfPID, ownID: ownID, home: home), instance: key)
        }
    }
}

public actor MaintenanceProbe {
    public init() {}

    public func refresh(includingApplications: Bool) async throws -> MaintenanceReadings {
        try Task.checkCancellation()
        let apps = includingApplications ? NSWorkspace.shared.runningApplications : []
        var start: [pid_t: AppMeasurement] = [:]
        let initialHost = HostMeasurement.read()
        for app in apps where !app.isTerminated {
            try Task.checkCancellation()
            let pid = app.processIdentifier
            start[pid] = AppMeasurement.read(pid: pid)
        }
        try await Task.sleep(for: .milliseconds(500))
        let endHost = HostMeasurement.read()
        var unique = Set<pid_t>()
        var measured: [MeasuredApplication] = []
        var unreadable = 0
        for app in apps where !app.isTerminated {
            try Task.checkCancellation()
            let pid = app.processIdentifier
            guard unique.insert(pid).inserted else { continue }
            guard let current = AppMeasurement.read(pid: pid),
                  let instance = ApplicationInstance(app, sample: current) else {
                if app.activationPolicy == .regular { unreadable += 1 }
                continue
            }
            if let original = start[pid], original.birth != current.birth { continue }
            let name = instance.regular ? (app.localizedName ?? instance.identifier) : instance.identifier
            measured.append(MeasuredApplication(instance: instance, name: name,
                                                footprint: current.footprint, cpu: start[pid].flatMap(current.percent)))
        }
        let loads = MeasuredApplication.group(measured, selfPID: getpid(), ownID: Bundle.main.bundleIdentifier,
                                             home: FileManager.default.homeDirectoryForCurrentUser)
        var pressure: UInt32 = 0
        var swap = xsw_usage()
        var n = MemoryLayout.size(ofValue: pressure)
        let pressureOK = sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &n, nil, 0) == 0
            && n == MemoryLayout.size(ofValue: pressure)
        n = MemoryLayout.size(ofValue: swap)
        let swapOK = sysctlbyname("vm.swapusage", &swap, &n, nil, 0) == 0 && n == MemoryLayout.size(ofValue: swap)
        return MaintenanceReadings(measuredAt: .now, cpuPercent: initialHost.flatMap { endHost?.percent(since: $0) },
                                   pressure: pressureOK ? .init(rawValue: pressure) : nil,
                                   swapUsed: swapOK ? swap.xsu_used : nil, thermal: ProcessInfo.processInfo.thermalState,
                                   apps: loads, unreadable: unreadable)
    }
}
