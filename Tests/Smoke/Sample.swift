// Built only by scripts/smoke.sh --sample. No live scan, Trash or journal fallback.
import SwiftUI
@testable import CleanupKit

enum SampleDisk {
    private static let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        .appendingPathComponent("CleanupView-Sample-\(UUID())", isDirectory: true)
    private static let home = root.appendingPathComponent("Sample", isDirectory: true)
    private static let system = home.appendingPathComponent("System/Caches", isDirectory: true)

    static func plan(areas: Set<SmartArea>, pins: [String]) -> ScanPlan {
        // .system normally adds absolute /Library paths. Substitute only our fixture.
        let selected = ScanPlan.smart(areas: areas.subtracting([.system]), projects: [],
                                      pins: pins, active: [], home: home)
        var roots = selected.roots.filter { $0.path.hasPrefix(home.path + "/") }
        if areas.contains(.system) { roots.append(ScanRoot(system, .system)) }
        return ScanPlan(roots: roots, pins: pins)
    }

    static let profile: DiskProfile = {
        var histogram = DiskProfile.Histogram()
        let sizes: [(DiskProfile.Category, Int64)] = [
            (.users, 295), (.applications, 146), (.system, 91), (.library, 68), (.other, 38)
        ]
        for (category, gb) in sizes {
            // Each size band contributes the same area, from smaller files to larger ones.
            for count in [512, 128, 32, 8, 2, 1] {
                let bytes = gb * 1_000_000_000 / 6 / Int64(count)
                for _ in 0..<count { try? histogram.add(bytes, to: category) }
            }
        }
        return DiskProfile(generation: "sample", groups: histogram.groups, bytes: histogram.bytes, partial: false)
    }()

    @MainActor static func makeWorkspace() throws -> Workspace {
        let manager = FileManager.default
        let bin = root.appendingPathComponent("TestBin", isDirectory: true)
        let journal = root.appendingPathComponent("TestJournal", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        try manager.createDirectory(at: bin, withIntermediateDirectories: false)
        var paths = Set<String>()
        func write(_ path: String, kb: Int, days: Int = 45) throws {
            let file = home.appendingPathComponent(path)
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 65, count: kb * 1024).write(to: file, options: .withoutOverwriting)
            try manager.setAttributes([.modificationDate: Date.now.addingTimeInterval(-Double(days) * 86_400)],
                                      ofItemAtPath: file.path)
            paths.insert(file.path)
        }
        for i in 1...12 {
            try write("Library/Caches/Studio/Preview-\(i).cache", kb: 125 + i * 34)
            try write("Library/Logs/Studio-\(i).log", kb: 12 + i * 8, days: i * 8)
        }
        try write("Library/Caches/Studio/Thumbnails.bin", kb: 1_300)
        try write("Library/Caches/Studio/Recent.cache", kb: 80, days: 0)
        try write("Library/Application Support/Slack/Cache/Images.dat", kb: 920)
        try write(".npm/_cacache/Build.dat", kb: 2_400)
        try write(".codex/cache/Renderer.bin", kb: 560)
        try write("Downloads/Studio.dmg", kb: 1_600)
        try write("System/Caches/Index.dat", kb: 320)
        try write(".ollama/models/Local.bin", kb: 850)
        try write(".codex/sessions/Example.jsonl", kb: 40)

        let allowed = paths
        let recovery = RecoveryStore(history: journal, home: home, trashDirectory: bin) { source in
            guard allowed.contains(source.path) else { throw CocoaError(.fileWriteNoPermission) }
            let target = bin.appendingPathComponent(UUID().uuidString + "-" + source.lastPathComponent)
            try FileManager.default.moveItem(at: source, to: target)
            return target
        }
        let workspace = Workspace(disk: StartupDisk(root: root, home: home), smartHome: home, recovery: recovery)
        workspace.smart.areas = Set(SmartArea.allCases)
        return workspace
    }
}

// Smart Care uses a memory-only catalog. The older filesystem fixture is
// retained for the scanner preview, but never initialized by this scene.
@main struct SmartSampleApp: App {
    @State private var session = CareSession()

    var body: some Scene {
        Window("CleanupView · 智能维护 · 样本模式", id: "smart-care") {
            SmartCare(session: session)
                .frame(minWidth: 935, minHeight: 610)
        }
        .defaultSize(width: 1200, height: 752)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("重新开始") { session.startOver() }
                    .keyboardShortcut("r")
                    .disabled(session.busy || session.stage == .welcome || session.review != nil)
                Button("查看日志") { session.log = true }
                    .keyboardShortcut("y")
                    .disabled(session.busy || session.review != nil)
            }
            CommandGroup(replacing: .appSettings) {
                Button("扫描设置…") { session.settings = true }
                    .keyboardShortcut(",")
                    .disabled(session.busy || session.review != nil)
            }
        }
    }
}
