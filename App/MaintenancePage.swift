import AppKit
import CleanupKit
import ServiceManagement
import SwiftUI

private extension ApplicationLoad {
    var cpuSort: Double { cpuPercent ?? -1 }
}

struct MaintenancePage: View {
    @Bindable var model: MaintenanceModel
    @Environment(Workspace.self) private var workspace
    @State private var confirmation: MaintenanceConfirmation?
    @State private var order = [KeyPathComparator(\ApplicationLoad.footprint, order: .reverse)]

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            if model.section != .startup {
                readings
                Divider()
            }
            switch model.section {
            case .repairs: repairs
            case .consumers: applications
            case .startup: startup
            }
        }
        .task(id: model.refreshID, priority: .utility) { await model.read() }
        .onChange(of: model.section) { model.refresh() }
        .alert(confirmation?.title ?? "", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), presenting: confirmation) { plan in
            Button("取消", role: .cancel) {}
            switch plan {
            case .batch:
                Button("运行") { model.perform(plan, workspace: workspace) }
            case .quit:
                Button("退出", role: .destructive) { model.perform(plan, workspace: workspace) }
            }
        } message: { plan in Text(plan.message) }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Picker("查看", selection: $model.section) {
                ForEach(MaintenanceSection.allCases, id: \.self) { section in
                    Text(section.rawValue).tag(section)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            .disabled(model.inProgress != nil)
            Spacer()
            if model.isReading {
                ProgressView().controlSize(.small)
            } else if let date = model.readings?.measuredAt, model.section != .startup {
                Text(date.formatted(date: .omitted, time: .standard)).font(.caption).foregroundStyle(.secondary)
            }
            Button("刷新", systemImage: "arrow.clockwise") { model.refresh() }
                .labelStyle(.iconOnly)
                .help("刷新当前页面")
                .disabled(model.isReading || model.inProgress != nil)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var readings: some View {
        HStack(spacing: 14) {
            metric("CPU", model.readings?.cpuPercent.map { Self.percent($0) } ?? "—")
            Spacer()
            metric("内存压力", pressure)
            Spacer()
            metric("已用交换空间", model.readings?.swapUsed.map(Self.memory) ?? "—")
            Spacer()
            metric("温度状态", thermal)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func metric(_ label: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit().fontWeight(.medium)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private var pressure: String {
        switch model.readings?.pressure {
        case .normal: "正常"
        case .warning: "偏高"
        case .critical: "很高"
        case nil: "—"
        }
    }

    private var thermal: String {
        switch model.readings?.thermal {
        case .nominal: "正常"
        case .fair: "温热"
        case .serious: "偏高"
        case .critical: "过高"
        default: "—"
        }
    }

    private var repairs: some View {
        VStack(spacing: 0) {
            advisory
            List(SystemRepair.allCases, id: \.self) { job in
                Toggle(isOn: Binding(
                    get: { model.selected.contains(job) },
                    set: { newValue in
                        if newValue { model.selected.insert(job) } else { model.selected.remove(job) }
                    }
                )) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(job.title).fontWeight(.medium)
                            Text(job.hint).font(.callout).foregroundStyle(.secondary)
                            if let result = model.results[job] {
                                Label(result.detail, systemImage: symbol(result.status))
                                    .font(.callout)
                                    .foregroundStyle(result.status == .complete ? Color.secondary : Color.primary)
                            }
                        }
                        Spacer()
                    }
                    .padding(.vertical, 5)
                }
                .toggleStyle(.checkbox)
                .disabled(model.inProgress != nil)
            }
            .listStyle(.inset)
            Divider()
            HStack {
                Text(model.summary).foregroundStyle(.secondary)
                Spacer()
                if model.inProgress != nil {
                    stopButton
                } else {
                    Button("运行所选任务…") { confirmation = .batch(model.orderedSelection) }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.selected.isEmpty || workspace.busy || workspace.protectionError ||
                                  model.readings?.thermal == .critical)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
    }

    @ViewBuilder private var advisory: some View {
        if model.readings?.thermal == .critical {
            Label("Mac 温度过高。请先减少负载，降温后刷新。", systemImage: "thermometer.high")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
        } else if model.readings?.pressure == .critical || model.readings?.pressure == .warning {
            HStack {
                Label("内存压力偏高。可先保存工作，退出闲置应用。", systemImage: "memorychip")
                Spacer()
                Button("查看应用占用") { model.section = .consumers }.disabled(model.inProgress != nil)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
    }

    private func symbol(_ status: MaintenanceOutcome.Status) -> String {
        switch status {
        case .complete: "checkmark.circle"
        case .skipped: "arrow.right.circle"
        case .failed, .unconfirmed: "exclamationmark.triangle"
        }
    }

    private var stopButton: some View {
        HStack {
            ProgressView().controlSize(.small)
            Button("停止") { model.stop() }.help("停止等待，并取消后续任务。已发送的请求可能生效。")
        }
    }

    private var applications: some View {
        let apps = model.readings?.apps.sorted(using: order) ?? []
        return VStack(spacing: 0) {
            if let message = model.inProgress ?? model.lastExit {
                HStack {
                    Text(message).lineLimit(2)
                    Spacer()
                    if model.inProgress != nil { stopButton }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
            }
            Table(apps, sortOrder: $order) {
                TableColumn("应用", value: \.name) { item in
                    Text(item.name).lineLimit(1).help("\(item.location.path)\nPID \(item.id) · 已计入 \(item.helperCount) 个辅助进程")
                }
                TableColumn("CPU", value: \.cpuSort) { item in
                    Text(item.cpuPercent.map(Self.percent) ?? "—").monospacedDigit()
                }.width(80)
                TableColumn("内存", value: \.footprint) { item in
                    Text(Self.memory(item.footprint)).monospacedDigit()
                }.width(90)
                TableColumn("操作") { item in
                    Button("退出…") { confirmation = .quit(item) }
                        .buttonStyle(.borderless)
                        .disabled(item.protection != nil || workspace.busy || workspace.protectionError || model.isReading)
                        .help(item.protection ?? "请求正常退出")
                }.width(60)
            }
            .overlay {
                if apps.isEmpty && !model.isReading {
                    ContentUnavailableView("暂无可读取的应用", systemImage: "macwindow")
                }
            }
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("统计应用及可识别的辅助进程。应用 CPU 达到 100% 代表占用一个核心。")
                    if let count = model.readings?.unreadable, count > 0 {
                        Text("有 \(count) 个应用无法读取。")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
                Button("打开活动监视器") {
                    NSWorkspace.shared.open(URL(filePath: "/System/Applications/Utilities/Activity Monitor.app"))
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
    }

    private var startup: some View {
        let filter = model.startupFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries = model.startup?.entries.filter {
            filter.isEmpty || $0.label.localizedCaseInsensitiveContains(filter)
                || $0.file.lastPathComponent.localizedCaseInsensitiveContains(filter)
        } ?? []
        return VStack(spacing: 0) {
            HStack(spacing: 16) {
                TextField("搜索启动配置", text: $model.startupFilter)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
                Spacer()
                Button("管理登录项与后台活动…") { SMAppService.openSystemSettingsLoginItems() }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Table(entries) {
                TableColumn("启动配置") { entry in
                    Text(entry.label).lineLimit(1).truncationMode(.middle)
                        .help("\(entry.label)\n\(entry.file.path)")
                }
                TableColumn("来源") { entry in Text(entry.source.rawValue) }.width(84)
                TableColumn("程序路径") { entry in
                    Text(entry.check.rawValue).foregroundStyle(entry.check == .missing ? Color.orange : .secondary)
                }.width(100)
                TableColumn("") { entry in
                    Button("在访达中显示", systemImage: "magnifyingglass") {
                        NSWorkspace.shared.activateFileViewerSelecting([entry.file])
                    }
                    .buttonStyle(.borderless)
                    .labelStyle(.iconOnly)
                    .disabled(entry.check == .unreadable)
                    .help("在访达中显示配置文件")
                }.width(28)
            }
            .overlay {
                if entries.isEmpty && !model.isReading {
                    ContentUnavailableView(filter.isEmpty ? "未发现可显示的启动配置" : "没有匹配的配置",
                                           systemImage: "macwindow")
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 3) {
                Text("仅核查启动代理和后台服务的配置文件。完整登录项与实际启用状态请在系统设置中查看。")
                if model.startup?.partial == true { Text("部分配置或目录未能完整检查。") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
    }

    private static func percent(_ amount: Double) -> String {
        amount.formatted(.number.precision(.fractionLength(1))) + "%"
    }

    private static func memory(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .memory)
    }
}
