@testable import CleanupKit
import Darwin
import Foundation
import Testing
import os

/// No subprocess, application, settings pane or real launch configuration is used in this suite.
private final class MaintenanceDouble: MaintenanceClient, PreviewInvocation, Sendable {
    struct State: Sendable {
        var commands: [[String]] = []
        var quits = [ApplicationInstance]()
        var cancelled = false
    }

    let session: MaintenanceSession
    let old: [ApplicationInstance]
    let after: [ApplicationInstance]
    let accepted: Bool
    let exited: Bool
    let exitCode: Int32?
    let startPreview: Bool
    private let state = OSAllocatedUnfairLock(initialState: State())
    let start = AsyncStream<Void>.makeStream()

    init(account: Bool = true, hot: Bool = false, old: [ApplicationInstance] = [], after: [ApplicationInstance] = [],
         accepted: Bool = true, exited: Bool = true, exitCode: Int32? = 0, startPreview: Bool = true) {
        session = MaintenanceSession(normalAccount: account, thermal: hot ? .critical : .nominal,
                                     home: URL(filePath: "/Users/Sample"), ownPID: 20, ownIdentifier: "org.sample.self")
        self.old = old
        self.after = after
        self.accepted = accepted
        self.exited = exited
        self.exitCode = exitCode
        self.startPreview = startPreview
    }

    var snapshot: State { state.withLock { $0 } }
    func runPreview(_ command: PreviewCommand) throws -> any PreviewInvocation {
        guard startPreview else { throw CocoaError(.executableNotLoadable) }
        state.withLock { $0.commands.append(command.arguments) }
        start.continuation.yield()
        return self
    }

    func stop() { state.withLock { $0.cancelled = true } }

    func instances(identifier: String) -> [ApplicationInstance] {
        (snapshot.quits.isEmpty ? old : after).filter { $0.identifier == identifier }
    }

    func requestExit(_ expected: ApplicationInstance) -> (@Sendable () -> Bool)? {
        guard old.contains(expected), accepted else { return nil }
        state.withLock { $0.quits.append(expected) }
        start.continuation.yield()
        return { [exited] in exited }
    }
}

private func sampleInstance(pid: pid_t = 40, birth: UInt64 = 1, id: String = "org.example.App",
                            path: String = "/Applications/Fixture.app", executable: String = "Fixture",
                            regular: Bool = true) -> ApplicationInstance {
    ApplicationInstance(pid: pid, birth: birth, bundle: URL(filePath: path, directoryHint: .isDirectory),
                        executable: URL(filePath: path + "/Contents/MacOS/" + executable, directoryHint: .notDirectory),
                        identifier: id, regular: regular)
}

private func sampleLoad(_ instance: ApplicationInstance) -> ApplicationLoad {
    ApplicationLoad(name: "Fixture", footprint: 5, cpuPercent: 10, helperCount: 0, protection: nil, instance: instance)
}

private func mockService(_ client: MaintenanceDouble) -> MaintenanceService {
    MaintenanceService(client: client, timeout: .zero)
}

private func maintenanceFixture() throws -> URL {
    let manager = FileManager.default
    let absolute = try #require(realpath(manager.temporaryDirectory.path, nil))
    defer { free(absolute) }
    let root = URL(filePath: String(cString: absolute), directoryHint: .isDirectory)
        .appending(path: "Maintenance-\(UUID())")
    try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return root
}

struct MaintenanceTests {
    @Test func hostAndAppCountersUseDifferentDenominators() {
        let initial = HostMeasurement(user: 1, system: 2, idle: 3, nice: .max)
        let end = HostMeasurement(user: 2, system: 4, idle: 7, nice: 0)
        #expect(end.percent(since: initial) == 50)
        #expect(initial.percent(since: initial) == nil)
        let first = AppMeasurement(pid: 41, birth: 1, cpu: 25, when: 100, footprint: 2)
        let busy = AppMeasurement(pid: 41, birth: 1, cpu: 175, when: 200, footprint: 2)
        #expect(busy.percent(since: first) == 150)
        #expect(first.percent(since: busy) == nil)
        let replaced = AppMeasurement(pid: 41, birth: 2, cpu: 225, when: 300, footprint: 2)
        #expect(replaced.percent(since: busy) == nil)
    }

    @Test func helpersCountOnceUnderAnUnambiguousParent() throws {
        let host = MeasuredApplication(instance: sampleInstance(), name: "App", footprint: 3, cpu: 70)
        let helper = MeasuredApplication(instance: sampleInstance(pid: 41, path: "/Applications/Fixture.app/Contents/Helpers/A.app",
                                                                regular: false), name: "A", footprint: 2, cpu: 40)
        let other = MeasuredApplication(instance: sampleInstance(pid: 42, path: "/Applications/Other.app", regular: false),
                                        name: "App", footprint: 50, cpu: 120)
        func aggregate(_ readings: [MeasuredApplication]) -> [ApplicationLoad] {
            MeasuredApplication.group(readings, selfPID: 100, ownID: nil, home: URL(filePath: "/Users/Sample"))
        }
        let only = try #require(aggregate([host, helper, other]).first)
        #expect(only.footprint == 5 && only.cpuPercent == 110 && only.helperCount == 1)
        let duplicate = MeasuredApplication(instance: sampleInstance(pid: 43), name: "App", footprint: 1, cpu: 10)
        let ambiguous = aggregate([host, duplicate, helper])
        #expect(ambiguous.count == 2 && ambiguous.allSatisfy { $0.helperCount == 0 })
        let incomplete = MeasuredApplication(instance: helper.instance, name: "A", footprint: 3, cpu: nil)
        #expect(aggregate([host, incomplete]).first?.cpuPercent == nil)
    }

    @Test func systemRepairsUseExactComponentsAndRequireFreshProcess() async throws {
        for repair in SystemRepair.allCases {
            guard case .component(let component) = repair.target else { continue }
            let path = "/System/Library/CoreServices/\(component.binary).app"
            let old = sampleInstance(id: component.identifier, path: path, executable: component.binary, regular: false)
            let fresh = sampleInstance(pid: 41, birth: 2, id: component.identifier, path: path,
                                       executable: component.binary, regular: false)
            let correct = MaintenanceDouble(old: [old], after: [fresh])
            #expect(await mockService(correct).perform(.repair(repair)).status == .complete)
            #expect(correct.snapshot.quits == [old])
            let impostor = sampleInstance(id: component.identifier, executable: component.binary, regular: false)
            let otherExecutable = sampleInstance(id: component.identifier, path: path, executable: "Other", regular: false)
            for invalid in [[], [impostor], [old, impostor], [otherExecutable]] {
                let blocked = MaintenanceDouble(old: invalid)
                #expect(await mockService(blocked).perform(.repair(repair)).status == .skipped)
                #expect(blocked.snapshot.quits.isEmpty)
            }
            for invalidAfter in [[], [old], [impostor]] {
                let unknown = MaintenanceDouble(old: [old], after: invalidAfter)
                #expect(await mockService(unknown).perform(.repair(repair)).status == .unconfirmed)
            }
        }
    }

    @Test func previewCommandsUseClosedArgumentsAndCheckResults() async {
        let client = MaintenanceDouble()
        let service = mockService(client)
        #expect(await service.perform(.repair(.quickLook)).status == .complete)
        #expect(await service.perform(.repair(.thumbnails)).status == .complete)
        #expect(client.snapshot.commands == [["-r"], ["-r", "cache"]])
        let timedOut = MaintenanceDouble(exitCode: nil)
        #expect(await mockService(timedOut).perform(.repair(.quickLook)).status == .unconfirmed)
        #expect(timedOut.snapshot.cancelled)
        let failure = MaintenanceDouble(exitCode: 8)
        #expect(await mockService(failure).perform(.repair(.quickLook)).status == .failed)
        let missing = MaintenanceDouble(startPreview: false)
        #expect(await mockService(missing).perform(.repair(.quickLook)).status == .failed)
        for blocked in [MaintenanceDouble(account: false), MaintenanceDouble(hot: true)] {
            #expect(await mockService(blocked).perform(.repair(.quickLook)).status == .skipped)
            #expect(blocked.snapshot.commands.isEmpty)
        }
    }

    @Test func cancellationCannotLaunchAnotherAction() async {
        let waiting = MaintenanceDouble(exitCode: nil)
        let service = MaintenanceService(client: waiting, timeout: .seconds(2))
        let task = Task { await service.perform(.repair(.thumbnails)) }
        var starts = waiting.start.stream.makeAsyncIterator()
        _ = await starts.next()
        #expect(await service.perform(.repair(.quickLook)).status == .skipped)
        task.cancel()
        #expect(await task.value.status == .unconfirmed)
        #expect(waiting.snapshot.cancelled)
        #expect(waiting.snapshot.commands == [["-r", "cache"]])
    }

    @Test func queuedAndInFlightQuitCancellationNeverEscalate() async {
        let app = sampleInstance()
        let request = MaintenanceIntent.quit(sampleLoad(app))
        let client = MaintenanceDouble(old: [app], exited: false)
        let service = MaintenanceService(client: client, timeout: .seconds(2))
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await service.perform(request)
        }
        #expect(await cancelled.value.status == .skipped)
        #expect(client.snapshot.quits.isEmpty)
        let live = Task { await service.perform(request) }
        var started = client.start.stream.makeAsyncIterator()
        _ = await started.next()
        live.cancel()
        #expect(await live.value.status == .unconfirmed)
        #expect(client.snapshot.quits == [app])
        #expect(client.snapshot.commands.isEmpty)
    }

    @Test func normalExitRejectsProtectedAndStaleApps() async {
        for blocked in [sampleInstance(pid: 20), sampleInstance(id: "org.sample.self"), sampleInstance(id: "com.apple.finder"),
                        sampleInstance(id: "org.VPN.client"), sampleInstance(path: "/Volumes/Test/Sample.app"),
                        sampleInstance(path: "/Applications/Test.app/Contents/Helpers/Helper.app"),
                        sampleInstance(regular: false), sampleInstance(path: "/Applications/CleanupView.app"),
                        sampleInstance(executable: "../../other")] {
            let client = MaintenanceDouble(old: [blocked])
            #expect(await mockService(client).perform(.quit(sampleLoad(blocked))).status == .skipped)
            #expect(client.snapshot.quits.isEmpty)
        }
        let expected = sampleInstance()
        let request = MaintenanceIntent.quit(sampleLoad(expected))
        let reused = MaintenanceDouble(old: [sampleInstance(birth: 2)])
        #expect(await mockService(reused).perform(request).status == .skipped)
        #expect(reused.snapshot.quits.isEmpty)
        let refused = MaintenanceDouble(old: [expected], accepted: false)
        #expect(await mockService(refused).perform(request).status == .skipped)
        let waiting = MaintenanceDouble(old: [expected], exited: false)
        #expect(await mockService(waiting).perform(request).status == .unconfirmed)
        let success = MaintenanceDouble(old: [expected])
        #expect(await mockService(success).perform(request).status == .complete)
        #expect(success.snapshot.quits == [expected])
    }

    @Test func startupInspectionHandlesMissingOfflineLinkedAndOversizeData() throws {
        let manager = FileManager.default
        let root = try maintenanceFixture()
        defer { try? manager.removeItem(at: root) }
        let config = root.appending(path: "LaunchAgents")
        try manager.createDirectory(at: config, withIntermediateDirectories: false)
        let executable = root.appending(path: "Dummy")
        try Data([0]).write(to: executable)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        func write(_ label: String, _ path: String) throws {
            let data = try PropertyListSerialization.data(fromPropertyList: [
                "Label": label, "ProgramArguments": [path, "--example-secret"]
            ], format: .binary, options: 0)
            try data.write(to: config.appending(path: label + ".plist"))
        }
        try write("first", executable.path)
        try write("second", root.appending(path: "missing").path)
        try write("offline", "/Volumes/InternalTest/Dummy")
        try write("outside", root.path + "/../elsewhere")
        try Data(count: 524_289).write(to: config.appending(path: "oversized.plist"))
        try manager.createSymbolicLink(at: config.appending(path: "link.plist"),
                                       withDestinationURL: config.appending(path: "first.plist"))
        try Data([1]).write(to: config.appending(path: "not.plist"))
        let inventory = try StartupInspection(roots: [.init(url: config, source: .account)], local: [root.path + "/"]).read()
        let states = Dictionary(uniqueKeysWithValues: inventory.entries.map { ($0.label, $0.check) })
        #expect(inventory.partial && states.count == 7)
        #expect(states["first"] == .present)
        #expect(states["second"] == .missing)
        #expect(states["offline"] == .unverified && states["outside"] == .unverified)
        #expect(states["link.plist"] == .unreadable && states["oversized.plist"] == .unreadable)
        #expect(states["not.plist"] == .unreadable)
        #expect(!String(describing: inventory).contains("example-secret"))
    }

    @Test func startupRejectsLinkedRootsHardLinksAndMalformedLabels() throws {
        let root = try maintenanceFixture()
        let manager = FileManager.default
        defer { try? manager.removeItem(at: root) }
        let folder = root.appending(path: "Local")
        let alias = root.appending(path: "Alias")
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: alias, withDestinationURL: folder)
        let file = folder.appending(path: "first.plist")
        let data = try PropertyListSerialization.data(fromPropertyList: ["Label": "linked"], format: .xml, options: 0)
        try data.write(to: file)
        try manager.linkItem(at: file, to: folder.appending(path: "second.plist"))
        let invalid = try PropertyListSerialization.data(fromPropertyList: ["Label": "line\nbreak"], format: .binary, options: 0)
        try invalid.write(to: folder.appending(path: "bad.plist"))
        let redirected = try StartupInspection(roots: [.init(url: alias, source: .account)], local: []).read()
        #expect(redirected.entries.isEmpty && redirected.partial)
        let direct = try StartupInspection(roots: [.init(url: folder, source: .account)], local: []).read()
        #expect(direct.entries.count == 3 && direct.entries.allSatisfy { $0.check == .unreadable })
        #expect(try Data(contentsOf: file) == data)
    }
}
