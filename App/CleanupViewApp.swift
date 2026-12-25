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
    var code: String {
        switch self {
        case .smart: "01"
        case .software: "02"
        case .tune: "03"
        case .files: "04"
        }
    }
    var symbol: String {
        switch self {
        case .smart: "record.circle"
        case .software: "square.grid.2x2"
        case .tune: "slider.vertical.3"
        case .files: "internaldrive"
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
        ZStack {
            AnodizedChassisBackground()

            VStack(spacing: 0) {
                ModuleBar()
                HardwareSeam()
                if workspace.protectionError {
                    Button {
                        workspace.panel = .exclusions
                    } label: {
                        Label("保留列表无法读取，已暂停操作。点击检查保留列表…", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(TE.orange, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 8)
                }
                Group {
                    switch workspace.module {
                    case .smart: ReviewPage(model: workspace.smart).id(Module.smart)
                    case .files: ReviewPage(model: workspace.files).id(Module.files).disabled(workspace.clearingIndex)
                    case .software: SoftwarePage(model: workspace.software).id(Module.software)
                    case .tune: MaintenancePage(model: workspace.maintenance).id(Module.tune)
                    }
                }
                .transition(.opacity)
                .animation(.easeOut(duration: 0.16), value: workspace.module)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .preferredColorScheme(.light)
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

/// Top Machined Anodized Aluminum Control Strip — Braun speaker grille, silkscreen model badge,
/// and 4 physical Teenage Engineering keycaps with live recessed orange LEDs.
/// Uses a single non-overlapping HStack so compact widths never collide.
private struct ModuleBar: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: Module?

    var body: some View {
        HStack(spacing: 12) {
            // Left: Braun-inspired perforated grille + silkscreen model code (leaves room for traffic lights)
            HStack(spacing: 10) {
                Spacer().frame(width: 72)
                SpeakerGrilleDots(columns: 5, rows: 3, dotSize: 2.2, spacing: 3.4)
                VStack(alignment: .leading, spacing: 1) {
                    Text("CV–01")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(TE.ink)
                    Text("field disk")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(TE.inkMuted)
                }
                .fixedSize()
            }

            Spacer(minLength: 6)

            // Center: 4 Tactile Hardware Keycaps in a CNC Recessed Channel
            HStack(spacing: 4.5) {
                ForEach(Module.allCases) { module in
                    let selected = workspace.module == module
                    let isScanning = workspace.scanning == module
                    Button {
                        workspace.selectModule(module)
                    } label: {
                        HStack(spacing: 6) {
                            HardwareLED(
                                isOn: selected || isScanning,
                                color: isScanning ? TE.ledGreen : TE.orange,
                                size: 5.8
                            )
                            Text(module.code)
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(selected ? Color.white.opacity(0.55) : TE.inkMuted)
                            Text(module.rawValue)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(selected ? .white : TE.ink.opacity(hovered == module ? 1 : 0.80))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 11)
                        .frame(height: 34)
                        .background {
                            ZStack {
                                // Physical keycap depth skirt
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(selected ? Color.black.opacity(0.65) : Color(red: 0.68, green: 0.675, blue: 0.662))
                                    .offset(y: selected ? 0.5 : 2.2)

                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: selected
                                                ? [TE.keycapDarkTop, TE.keycapDarkBottom]
                                                : [hovered == module ? Color(white: 0.985) : TE.keycapTop, TE.keycapBottom],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(Color.black.opacity(selected ? 0.55 : 0.18), lineWidth: 0.85)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(
                                                LinearGradient(
                                                    colors: [Color.white.opacity(selected ? 0.16 : 0.90), .clear],
                                                    startPoint: .top,
                                                    endPoint: .bottom
                                                ),
                                                lineWidth: 0.8
                                            )
                                            .padding(0.8)
                                    )
                            }
                        }
                        .offset(y: selected ? 1.5 : 0)
                        .shadow(color: Color.black.opacity(selected ? 0.10 : 0.14), radius: selected ? 1 : 2.5, y: selected ? 0.5 : 1.5)
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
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
            .fixedSize()
            .padding(4)
            .background(TE.panelWell, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.black.opacity(0.14), lineWidth: 0.9))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: workspace.module)

            Spacer(minLength: 6)

            // Right: Machined Utility Keys (Exclusions + History)
            HStack(spacing: 7) {
                Button("保留列表", systemImage: "shield") { workspace.panel = .exclusions }
                    .help("保留列表 ⌘,")
                Button("操作记录", systemImage: "clock.arrow.circlepath") { workspace.panel = .history }
                    .help("查看移到废纸篓的项目和恢复记录 ⌘Y")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(HardwareIconKeyStyle(size: 32))
            .padding(.trailing, 18)
        }
        .buttonStyle(.plain)
        .frame(height: 68)
        .background {
            if #available(macOS 15, *) {
                Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture())
            }
        }
    }
}

private struct ExclusionsView: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @State private var selection = Set<String>()
    @State private var resetting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                HardwareLED(isOn: !workspace.protectedPaths.isEmpty, color: TE.orange, size: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text("保留列表").font(.system(size: 16, weight: .bold)).foregroundStyle(TE.ink)
                    Text("列出的文件和文件夹不会被移除，修改后需要重新扫描。")
                        .font(.system(size: 11.5)).foregroundStyle(TE.inkSecondary)
                }
                Spacer()
                MachinedScrew(diameter: 10)
            }

            FlushOLEDWindow(padding: 10, radius: 10) {
                if workspace.protectedPaths.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "shield").font(.system(size: 24, weight: .light)).foregroundStyle(TE.oledMuted)
                        Text("NO PROTECTED PATHS")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(TE.oledDim)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(workspace.protectedPaths, id: \.self) { path in
                                let picked = selection.contains(path)
                                Button {
                                    if picked { selection.remove(path) } else { selection.insert(path) }
                                } label: {
                                    HStack(spacing: 10) {
                                        HardwareLED(isOn: picked, color: TE.orange, size: 5.5)
                                        Text(path.shortPath)
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(picked ? .white : TE.oledInk.opacity(0.82))
                                            .lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 10)
                                    .frame(height: 34)
                                    .background(Color.white.opacity(picked ? 0.14 : 0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(path)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 8) {
                Button {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = true
                    panel.showsHiddenFiles = true
                    panel.prompt = "添加"
                    if panel.runModal() == .OK {
                        workspace.updateExclusions(workspace.protectedPaths + panel.urls.map(\.path))
                    }
                } label: {
                    Label("添加路径…", systemImage: "plus")
                }
                .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                .disabled(workspace.busy || workspace.protectionError)
                #if CLEANUPVIEW_SAMPLE
                .disabled(true)
                #endif

                Button {
                    if workspace.protectionError { resetting = true }
                    else { removeSelection() }
                } label: {
                    Label("移除所选", systemImage: "minus")
                }
                .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                .disabled(workspace.busy || selection.isEmpty)

                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(TactileKeyButtonStyle(tone: .orange, compact: true, minWidth: 76))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .alert("重置损坏的保留列表？", isPresented: $resetting) {
            Button("取消", role: .cancel) {}
            Button("重置", role: .destructive) { removeSelection() }
        } message: { Text("原有记录无法读取，重置后需要重新添加保留位置。") }
        .padding(20)
        .frame(width: 560, height: 390)
        .background(AnodizedChassisBackground())
        .preferredColorScheme(.light)
    }

    private func removeSelection() {
        workspace.updateExclusions(workspace.protectedPaths.filter { !selection.contains($0) })
        selection.removeAll()
    }
}
