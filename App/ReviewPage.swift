import AppKit
import CleanupKit
import SwiftUI

struct ReviewPage: View {
    @Bindable var model: ReviewModel
    @Environment(Workspace.self) private var workspace
    @State private var details = false
    @State private var dropped = false

    var body: some View {
        VStack(spacing: 0) {
            if model.wholeMac && !model.reviewing && !model.moving && (model.startup != nil || model.index != nil) {
                StartupCapacity()
                Divider()
            }
            if let page = model.smartPage {
                let detailsOpen = page == .category || page == .review
                // Keep the platter and results list mounted while inspecting files.
                SmartHome(model: model) { details = true }
                    .opacity(detailsOpen ? 0 : 1)
                    .disabled(detailsOpen)
                    .allowsHitTesting(!detailsOpen)
                    .accessibilityHidden(detailsOpen)
                    .overlay {
                        if detailsOpen { inventory }
                    }
            } else if model.moving {
                ProgressView(value: Double(model.processed), total: Double(max(1,model.total.count))) {
                    Text("正在移到废纸篓")
                } currentValueLabel: {
                    Text("\(model.processed) / \(model.total.count)").monospacedDigit()
                }
                .frame(width: 320, height: 86)
                Button("停止") { model.stop() }
            } else if let session = model.startup {
                StartupProgress(model: model, session: session)
            } else if model.scanning {
                ScanProgressPage(model: model)
            } else if let result = model.result {
                ContentUnavailableView {
                    Label("操作结果", systemImage: "list.clipboard")
                } description: {
                    Text(result)
                } actions: {
                    Button("查看操作记录") { workspace.panel = .history }
                    Button("完成") { model.invalidate() }.keyboardShortcut(.defaultAction)
                }
            } else if model.index != nil {
                inventory
            } else {
                analysisStart
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert("无法完成操作", isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })) {
            Button("好") { model.failure = nil }
        } message: { Text(model.failure ?? "") }
        .alert("重新扫描？", isPresented: $model.confirmRescan) {
            Button("取消", role: .cancel) {}
            Button("重新扫描") { model.start(workspace) }
        } message: {
            Text("本次调整的勾选将重置。新结果会按建议重新选择。")
        }
        .sheet(isPresented: $details) { ScanInfo(model: model) }
        .overlay {
            if dropped && acceptsFolder {
                RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor, lineWidth: 2)
                    .padding(8).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard acceptsFolder, urls.count == 1, let url = urls.first else { return false }
            return workspace.analyzeFolder(url)
        } isTargeted: { dropped = $0 }
    }

    private var acceptsFolder: Bool {
        !model.smart && !model.reviewing && !model.moving && workspace.canPickFolder
    }

    private var inventory: some View {
        VStack(spacing: 0) {
            InventoryBrowser(model: model)
            Divider()
            actionBar
        }
    }

    private var analysisStart: some View {
        ContentUnavailableView {
            Label("分析整个 Mac", systemImage: "internaldrive")
                .symbolRenderingMode(.hierarchical).foregroundStyle(Color.accentColor)
        } description: {
            Text("查看启动磁盘的空间分布和大文件，也可拖入文件夹单独分析。")
        } actions: {
            HStack {
                Button("选择文件夹…") { workspace.openFolder() }
                Button("分析整个 Mac") { workspace.analyzeMac() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                Menu("扫描选项", systemImage: "ellipsis.circle") {
                    StartupIndexActions(workspace: workspace)
                }.labelStyle(.iconOnly).fixedSize()
            }.disabled(workspace.busy)
        }
    }

    private var actionBar: some View {
        HStack(spacing: 12) {
            if let pulse = model.pulse {
                Button {
                    details = true
                } label: {
                    Label(pulse.partial ? "部分可读" : "扫描详情",
                          systemImage: pulse.partial ? "exclamationmark.triangle" : "info.circle")
                }
                .buttonStyle(.borderless)
                .help("覆盖范围、统计和扫描缺口")
            }
            if !model.reviewing {
                Menu("更多操作", systemImage: "ellipsis.circle") {
                    Button("重新扫描") { model.requestRescan(workspace) }.disabled(workspace.busy)
                    if model.wholeMac { StartupIndexActions(workspace: workspace) }
                    if !model.smart && !model.wholeMac {
                        Button("分析整个 Mac") { workspace.analyzeMac() }.disabled(workspace.busy)
                    }
                    Button(model.smart ? "更改扫描范围" : "选择其他文件夹…") {
                        if model.smart {
                            workspace.panel = .scanScope
                        } else {
                            workspace.openFolder()
                        }
                    }.disabled(workspace.busy)
                    Divider()
                    if model.smart {
                        Button("检查所选项") { model.review() }.disabled(model.total.count == 0)
                        Button("仅选建议项") { model.resetSelection(suggested: true) }
                    }
                    Button("取消全部选择") { model.resetSelection(suggested: false) }.disabled(model.total == .empty)
                    Button("关闭本次结果") { model.invalidate() }
                }
                .labelStyle(.iconOnly).fixedSize().disabled(!model.canEdit)
            }
            Spacer()
            if model.editing || model.loading { DelayedIndicator() }
            Text("已选 \(model.total.count) 项 · \(diskSize(model.total.bytes))")
                .foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            if model.reviewing {
                MoveSelectionButton(model: model)
                    .buttonStyle(.borderedProminent)
            } else if model.smart {
                Button("完成") { model.back() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.editing)
            } else {
                Button("检查所选项") { model.review() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.total.count == 0 || !model.canEdit)
            }
        }
        .padding(.horizontal,18).padding(.vertical,14)
    }
}

struct MoveSelectionButton: View {
    let model: ReviewModel
    @Environment(Workspace.self) private var workspace
    @State private var pending: ReviewModel.MoveSelection?

    var body: some View {
        Button(model.reviewing ? "移到废纸篓…" : "快速清理") {
            pending = model.moveSelection
        }
        .disabled(model.moveSelection == nil || workspace.busy || workspace.panel != nil || workspace.protectionError)
        .alert("将所选的 \(pending?.total.count ?? 0) 项移到废纸篓？", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { selection in
            Button("取消", role: .cancel) {}
            Button("移到废纸篓", role: .destructive) { model.move(workspace, confirming: selection) }
        } message: { selection in
            Text("所选文件占用 \(diskSize(selection.total.bytes))。清空废纸篓前仍占用磁盘空间。文件变动、正在使用或权限不足时会跳过。")
        }
    }
}

struct ScanScope: View {
    let model: ReviewModel
    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @State private var areas: Set<SmartArea>
    @State private var projects: [URL]

    init(model: ReviewModel) {
        self.model = model
        _areas = State(initialValue: model.areas)
        _projects = State(initialValue: model.projects)
    }

    private var rescan: Bool {
        model.index != nil && (areas != model.areas || projects != model.projects)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("扫描范围") {
                    ForEach(SmartArea.allCases) { area in
                        HStack(spacing: 12) {
                            Image(systemName: area.symbol).frame(width: 20)
                                .foregroundStyle(Color.accentColor).font(.title3)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(area.title)
                                Text(area.detail).font(.caption).foregroundStyle(.secondary)
                            }.layoutPriority(1)
                            Spacer()
                            Toggle(area.title, isOn: Binding(get: { areas.contains(area) }, set: { enabled in
                                if enabled { areas.insert(area) } else { areas.remove(area) }
                            })).labelsHidden().toggleStyle(.checkbox)
                        }
                        .padding(.vertical,2)
                    }
                }
                Section("项目构建和依赖") {
                    ForEach(projects, id: \.self) { url in
                        HStack {
                            Label(url.path.shortPath, systemImage: "folder").truncationMode(.middle).lineLimit(1)
                            Spacer()
                            Button("移除", systemImage: "minus.circle") { projects.removeAll { $0 == url } }
                                .buttonStyle(.borderless).labelStyle(.iconOnly)
                        }
                    }
                    Button("添加项目文件夹…", systemImage: "plus") {
                        workspace.chooseFolder(title: "只统计项目构建产物和依赖", prompt: "添加") { url in
                            if !projects.contains(url) { projects.append(url) }
                        }
                    }
                    #if CLEANUPVIEW_SAMPLE
                    .disabled(true)
                    #endif
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                let empty = areas.isEmpty && projects.isEmpty
                let hint = rescan ? "重新扫描会重置本次勾选。" : "扫描只读取文件信息，移除前可逐项检查。"
                Text(empty ? "请选择扫描范围或添加项目文件夹。" : hint).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(rescan ? "重新扫描" : "完成") {
                    let restart = rescan
                    model.areas = areas
                    model.projects = projects
                    dismiss()
                    if restart { model.start(workspace) }
                }
                .disabled(empty || (rescan && (workspace.busy || !model.canEdit)))
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
        }
        .frame(width: 520, height: 495)
    }
}

struct ScanProgressPage: View {
    let model: ReviewModel
    var body: some View {
        VStack(spacing: 14) {
            if !model.smart { ProgressView().controlSize(.large) }
            Text(model.pulse?.indexing == true ? "正在整理结果" : "正在扫描").font(.title2.bold())
            let value = model.pulse?.totals ?? DiskUsage()
            Text("\(value.files) 个文件 · \(diskSize(value.allocated))").monospacedDigit().foregroundStyle(.secondary)
            if let pulse = model.pulse {
                VStack(spacing: 8) {
                    if model.smart {
                        ForEach(pulse.groups.keys.sorted().prefix(6),id: \.self) { key in
                            LabeledContent(key.groupName, value: diskSize(pulse.groups[key]?.allocated ?? 0))
                        }
                    } else {
                        ForEach(pulse.largest.prefix(6),id: \.name) { item in
                            LabeledContent(item.name, value: diskSize(item.bytes))
                        }
                    }
                }.lineLimit(1).truncationMode(.middle).frame(width: model.smart ? nil : 360)
            }
            Button("停止扫描") { model.stop() }.keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: .infinity,maxHeight: .infinity)
    }
}

// A short lookup or checkbox edit should not flash a spinner or move controls.
private struct DelayedIndicator: View {
    @State private var shown = false
    var body: some View {
        Color.clear.frame(width: 16, height: 16)
            .overlay { if shown { ProgressView().controlSize(.small) } }
            .task {
                do {
                    try await Task.sleep(for: .milliseconds(220))
                    shown = true
                } catch {}
            }
    }
}
