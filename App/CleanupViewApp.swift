import AppKit
import CleanupKit
import Observation
import SwiftUI

enum Module: String, CaseIterable, Identifiable {
    case smart = "智能清理"
    case software = "软件卸载"
    case tune = "系统优化与提速"
    case files = "文件分析"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .smart: "sparkles"
        case .software: "square.grid.2x2"
        case .tune: "gauge.with.dots.needle.67percent"
        case .files: "folder"
        }
    }
}

@MainActor @Observable
final class Workspace {
    enum Panel: String, Identifiable {
        case history, exclusions, scanScope
        var id: Self { self }
    }

    var module: Module = .smart
    var panel: Panel?
    let recovery: RecoveryStore
    let smartHome: URL
    let smart = ReviewModel(smart: true)
    let files: ReviewModel
    let software: SoftwareModel
    let maintenance = MaintenanceModel()
    private(set) var isOperating = false
    private(set) var clearingIndex = false
    var confirmClearIndex = false
    var clearIndexFailed = false
    private(set) var protectedPaths: [String]
    var protectionError = false
    var scanning: Module? {
        if smart.scanning { return .smart }
        if files.scanning { return .files }
        return nil
    }
    var busy: Bool { isOperating || clearingIndex || scanning != nil }
    var canClearIndex: Bool {
        !busy && panel == nil && !software.scanning && !software.inspecting && !software.checkingExtra
            && !maintenance.isReading && !smart.loading && !smart.editing
            && !files.loading && !files.editing && !files.reviewing
    }

    private static let key = "CleanupView.Exclusions.v1"

    init(software: SoftwareModel = SoftwareModel(), disk: StartupDisk = .current,
         smartHome: URL = FileManager.default.homeDirectoryForCurrentUser,
         recovery: RecoveryStore = RecoveryStore()) {
        self.software = software
        self.smartHome = smartHome
        self.recovery = recovery
        files = ReviewModel(smart: false, disk: disk)
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.key) == nil {
            protectedPaths = []
        } else if let list = defaults.stringArray(forKey: Self.key),
                  list.allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") && !$0.split(separator: "/").contains("..") }) {
            protectedPaths = list
        } else {
            protectedPaths = ["/"]
            protectionError = true
        }
    }

    func updateExclusions(_ paths: [String]) {
        guard !busy else { return }
        let list = Set(paths).sorted()
        UserDefaults.standard.set(list, forKey: Self.key)
        protectedPaths = list
        protectionError = false
        smart.invalidate()
        files.invalidate()
    }

    func beginOperation() -> Bool {
        guard !busy, !protectionError else { return false }
        isOperating = true
        return true
    }
    func endOperation(filesChanged: Bool = false, softwareHandled: Bool = false) {
        isOperating = false
        if filesChanged && !softwareHandled { software.invalidate() }
        if filesChanged {
            if smart.index != nil { smart.invalidate() }
            if files.index != nil || files.startup?.spaceOnly == true { files.invalidate() }
        }
    }

    func selectModule(_ destination: Module) {
        module = destination
        // Only an intentional tab or keyboard action begins the first scan.
        // Restoring a view, switching back or cancelling never starts another one.
        if destination == .files, !files.hasStarted, !busy { analyzeMac() }
    }

    func analyzeMac(forceFull: Bool = false) {
        guard !busy else { return }
        module = .files
        files.folder = nil
        files.start(self, forceFull: forceFull)
    }

    func clearStartupIndex(using clear: @MainActor () async -> Bool = { await ScanEngine.clearStartupIndex() }) async {
        guard canClearIndex else { return }
        clearingIndex = true
        defer { clearingIndex = false }
        // Keep the open result on failure. Manually selected folders have
        // their own transient snapshot and are independent of the Mac index.
        if await clear() {
            if files.wholeMac { files.invalidate() }
        } else {
            clearIndexFailed = true
        }
    }

    var canPickFolder: Bool { !busy || scanning == .files }

    func openFolder() {
        guard canPickFolder else { return }
        chooseFolder(title: "选择要分析的本地文件夹", prompt: "分析") { [weak self] url in
            self?.analyzeFolder(url)
        }
    }

    @discardableResult
    func analyzeFolder(_ url: URL) -> Bool {
        guard canPickFolder, url.isFileURL, url.hasDirectoryPath else { return false }
        if files.scanning { files.stop() }
        module = .files
        files.folder = url
        files.start(self)
        return true
    }

    func startCurrent() {
        guard !busy else { return }
        switch module {
        case .smart: smart.requestRescan(self)
        case .files: files.start(self)
        case .software: software.refresh()
        case .tune: maintenance.refresh()
        }
    }

    func chooseFolder(title: String, prompt: String, completion: @escaping @MainActor (URL) -> Void) {
        let picker = NSOpenPanel()
        picker.title = title
        picker.prompt = prompt
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = false
        picker.resolvesAliases = false
        picker.begin { response in
            if response == .OK, let url = picker.url { completion(url) }
        }
    }
}

@main
struct CleanupViewApp: App {
    @State private var workspace = Workspace()

    var body: some Scene {
        Window("CleanupView", id: "main") {
            WorkspaceView()
                .environment(workspace)
                .frame(minWidth: 860, minHeight: 530)
        }
        .defaultSize(width: 1010, height: 660)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("分析整个 Mac") { workspace.analyzeMac() }
                    .disabled(workspace.busy || workspace.panel != nil)
                Button("分析文件夹…") { workspace.openFolder() }
                    .keyboardShortcut("o").disabled(!workspace.canPickFolder || workspace.panel != nil)
                Button("重新扫描") { workspace.startCurrent() }
                    .keyboardShortcut("r").disabled(workspace.busy || workspace.panel != nil)
                Divider()
                StartupIndexActions(workspace: workspace)
            }
            CommandGroup(after: .sidebar) {
                ForEach(Array(Module.allCases.enumerated()), id: \.offset) { i, module in
                    Button(module.rawValue) { workspace.selectModule(module) }
                        .keyboardShortcut(KeyEquivalent(Character(String(i + 1))))
                }
                Divider()
                Button("操作记录…") { workspace.panel = .history }.keyboardShortcut("y")
                Button("保留列表…") { workspace.panel = .exclusions }.keyboardShortcut(",")
            }
        }
    }
}

struct StartupIndexActions: View {
    let workspace: Workspace

    var body: some View {
        Button("完整重新扫描整个 Mac") { workspace.analyzeMac(forceFull: true) }
            .disabled(workspace.busy || workspace.panel != nil || workspace.files.reviewing)
        Button("清除本机索引…", role: .destructive) { workspace.confirmClearIndex = true }
            .disabled(!workspace.canClearIndex)
    }
}

struct WorkspaceView: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        @Bindable var workspace = workspace
        let home = workspace.module == .smart && workspace.smart.smartPage != nil
        VStack(spacing: 0) {
            ModuleBar()
            if workspace.protectionError {
                Button("保留列表无法读取，已暂停操作。检查保留列表…") { workspace.panel = .exclusions }
                    .buttonStyle(.link).padding(10)
            }
            switch workspace.module {
            case .smart: ReviewPage(model: workspace.smart).id(Module.smart)
            case .files: ReviewPage(model: workspace.files).id(Module.files).disabled(workspace.clearingIndex)
            case .software: SoftwarePage(model: workspace.software)
            case .tune: MaintenancePage(model: workspace.maintenance)
            }
        }
        .background(home ? SmartHome.backdrop : Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea(.container, edges: .top)
        .preferredColorScheme(home ? .dark : nil)
        .sheet(item: $workspace.panel) { panel in
            switch panel {
            case .exclusions: ExclusionsView()
            case .history: RecoveryPage(store: workspace.recovery)
            case .scanScope: ScanScope(model: workspace.smart)
            }
        }
        .alert("清除本机索引？", isPresented: $workspace.confirmClearIndex) {
            Button("取消", role: .cancel) {}
            Button("清除索引", role: .destructive) {
                Task { await workspace.clearStartupIndex() }
            }.disabled(!workspace.canClearIndex)
        } message: {
            Text("将清除保存在本机的目录统计与文件索引，并关闭整机分析结果。你的文件会保留，下次分析整个 Mac 时将完整扫描。")
        }
        .alert("无法清除本机索引", isPresented: $workspace.clearIndexFailed) {
            Button("好") {}
        } message: {
            Text("请稍后再试。当前扫描结果已保留。")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            workspace.smart.invalidate()
            workspace.files.invalidate()
            workspace.software.stopScan()
            workspace.maintenance.stop()
            workspace.software.stopOperation()
        }
    }
}

private struct ModuleBar: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selection
    @State private var hovered: Module?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Module.allCases) { module in
                let selected = workspace.module == module
                Button {
                    workspace.selectModule(module)
                } label: {
                    HStack(spacing: 7) {
                        if workspace.scanning == module {
                            ProgressView().controlSize(.small).frame(width: 16)
                        } else {
                            Image(systemName: module.symbol).frame(width: 16)
                        }
                        Text(module.rawValue)
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary.opacity(selected || hovered == module ? 1 : 0.62))
                    .padding(.horizontal, 15).frame(height: 34)
                    .background {
                        if selected {
                            Capsule().fill(.primary.opacity(0.13))
                                .overlay(Capsule().strokeBorder(.primary.opacity(0.08)))
                                .matchedGeometryEffect(id: "selection", in: selection)
                        }
                    }
                    .contentShape(Capsule())
                }
                #if CLEANUPVIEW_SAMPLE
                .disabled(module != .smart)
                #endif
                .onHover { inside in
                    if inside { hovered = module } else if hovered == module { hovered = nil }
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(module.rawValue)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.26), value: workspace.module)
        .padding(4)
        .background(.primary.opacity(0.045), in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.08)))
        .frame(maxWidth: .infinity)
        .overlay(alignment: .trailing) {
            HStack(spacing: 4) {
                Button("保留列表", systemImage: "shield") { workspace.panel = .exclusions }
                    .help("保留列表 ⌘,")
                Button("操作记录", systemImage: "clock.arrow.circlepath") { workspace.panel = .history }
                    .help("查看移到废纸篓的项目和恢复记录 ⌘Y")
            }
            .labelStyle(.iconOnly).font(.system(size: 16))
            .buttonStyle(UtilityButtonStyle()).padding(.trailing, 22)
        }
        .buttonStyle(.plain)
        .frame(height: 76)
        .background {
            if #available(macOS 15, *) {
                Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture())
            }
        }
    }
}

private struct UtilityButtonStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary.opacity(hovered ? 1 : 0.7))
            .frame(width: 34, height: 34)
            .background(.primary.opacity(configuration.isPressed ? 0.16 : hovered ? 0.09 : 0), in: Circle())
            .contentShape(Circle())
            .onHover { hovered = $0 }
    }
}

private struct ExclusionsView: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @State private var selection = Set<String>()
    @State private var resetting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("保留列表").font(.title2.bold())
            Text("列出的文件和文件夹不会被移除。修改后需要重新扫描。")
                .foregroundStyle(.secondary)
            List(workspace.protectedPaths, id: \.self, selection: $selection) { path in
                Label(path, systemImage: "shield").lineLimit(1).truncationMode(.middle).help(path)
            }
            .overlay {
                if workspace.protectedPaths.isEmpty { Text("尚未添加项目").foregroundStyle(.secondary) }
            }
            .border(.separator)
            HStack {
                ControlGroup {
                    Button("添加", systemImage: "plus") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = true
                        panel.canChooseDirectories = true
                        panel.allowsMultipleSelection = true
                        panel.showsHiddenFiles = true
                        panel.prompt = "添加"
                        if panel.runModal() == .OK {
                            workspace.updateExclusions(workspace.protectedPaths + panel.urls.map(\.path))
                        }
                    }.disabled(workspace.protectionError)
                    #if CLEANUPVIEW_SAMPLE
                    .disabled(true)
                    #endif
                    Button("移除", systemImage: "minus") {
                        if workspace.protectionError { resetting = true }
                        else { removeSelection() }
                    }.disabled(selection.isEmpty)
                }.labelsHidden().disabled(workspace.busy)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .alert("重置损坏的保留列表？", isPresented: $resetting) {
            Button("取消", role: .cancel) {}
            Button("重置", role: .destructive) { removeSelection() }
        } message: { Text("原有记录无法读取，重置后需要重新添加保留位置。") }
        .padding(22).frame(width: 550, height: 380)
    }

    private func removeSelection() {
        workspace.updateExclusions(workspace.protectedPaths.filter { !selection.contains($0) })
        selection.removeAll()
    }
}
