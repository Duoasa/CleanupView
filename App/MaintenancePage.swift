import AppKit
import CleanupKit
import ServiceManagement
import SwiftUI

private extension SystemRepair {
    var code: String {
        switch self {
        case .quickLook: "M1"
        case .thumbnails: "M2"
        case .inputMenu: "M3"
        case .spotlight: "M4"
        case .notifications: "M5"
        case .dock: "M6"
        }
    }

    var symbol: String {
        switch self {
        case .quickLook: "eye"
        case .thumbnails: "photo.on.rectangle"
        case .inputMenu: "keyboard"
        case .spotlight: "magnifyingglass"
        case .notifications: "bell"
        case .dock: "dock.rectangle"
        }
    }
}

struct MaintenancePage: View {
    @Bindable var model: MaintenanceModel
    @Environment(Workspace.self) private var workspace
    @State private var confirmation: MaintenanceConfirmation?
    @State private var sortColumn: AppSort = .memory
    @State private var sortAscending = false
    @State private var cpuHistory: [Double] = []

    private enum AppSort { case name, cpu, memory }

    var body: some View {
        VStack(spacing: 0) {
            controls
            if model.section != .startup {
                oledTelemetryDeck
            }
            switch model.section {
            case .repairs: repairs
            case .consumers: applications
            case .startup: startup
            }
        }
        .task(id: model.refreshID, priority: .utility) { await model.read() }
        .onChange(of: model.readings?.measuredAt) {
            if let pct = model.readings?.cpuPercent {
                let sample = min(1, max(0.05, pct / 100.0))
                if cpuHistory.isEmpty {
                    cpuHistory = [0.78, 0.94, 0.82, 1.08, 0.90, 1.05, 0.95, 1.0].map { min(1, max(0.05, sample * $0)) }
                } else {
                    cpuHistory.append(sample)
                    if cpuHistory.count > 18 { cpuHistory.removeFirst(cpuHistory.count - 18) }
                }
            }
        }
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

    // MARK: - Top Controls

    private var controls: some View {
        HStack(spacing: 12) {
            MechanicalSegmentedControl(
                options: MaintenanceSection.allCases,
                selection: $model.section,
                label: \.rawValue
            )
            .disabled(model.inProgress != nil)

            Spacer()

            if model.isReading {
                ProgressView().controlSize(.small)
            } else if let date = model.readings?.measuredAt, model.section != .startup {
                Text("SYNC " + date.formatted(date: .omitted, time: .standard))
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(TE.inkMuted)
                    .monospacedDigit()
            }

            Button("刷新", systemImage: "arrow.clockwise") { model.refresh() }
                .labelStyle(.iconOnly)
                .buttonStyle(HardwareIconKeyStyle(size: 30))
                .help("刷新当前页面")
                .disabled(model.isReading || model.inProgress != nil)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 11)
    }

    // MARK: - OP-1 Field Wide Flush Black Glass OLED Hardware Oscilloscope Deck

    private var oledTelemetryDeck: some View {
        let cpuRatio = min(1, max(0, (model.readings?.cpuPercent ?? 0) / 100.0))
        let cpuTint: Color = cpuRatio > 0.85 ? TE.ledRed : cpuRatio > 0.65 ? TE.ochre : TE.orange
        let trace = cpuHistory.count >= 2 ? cpuHistory : [0.08, 0.14, 0.11, 0.16, 0.12, max(0.08, cpuRatio)]

        let swapBytes = model.readings?.swapUsed ?? 0
        let swapRatio = swapBytes == 0 ? 0.0 : min(1, max(0.08, Double(swapBytes) / Double(8 * 1024 * 1024 * 1024)))

        return FlushOLEDWindow(padding: 16, radius: 13) {
            HStack(spacing: 18) {
                // Module 1: CPU Live Vector Oscilloscope
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("CPU LOAD")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(TE.oledMuted)
                        Spacer()
                        Text(model.readings?.cpuPercent.map { Self.percent($0) } ?? "—")
                            .font(.system(size: 17, weight: .bold, design: .monospaced))
                            .foregroundStyle(cpuTint)
                            .monospacedDigit()
                            .contentTransition(.numericText())
                    }
                    VectorOscilloscope(samples: trace, color: cpuTint)
                        .frame(height: 36)
                }
                .frame(maxWidth: .infinity)

                oledVerticalSeparator

                // Module 2: Memory Pressure Segmented Gauge
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("MEM PRESSURE")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(TE.oledMuted)
                        Spacer()
                        HardwareLED(isOn: true, color: pressure.tint, size: 6)
                    }
                    Text(pressure.text)
                        .font(.system(size: 18, weight: .bold, design: .monospaced))
                        .foregroundStyle(TE.oledInk)
                    LCDMeterBar(fraction: pressure.ratio, tint: pressure.tint, cells: 14, height: 6, spacing: 2, onDarkOLED: true)
                }
                .frame(width: 158)

                oledVerticalSeparator

                // Module 3: Swap Space Counter
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("SWAP")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(TE.oledMuted)
                        Spacer()
                        Text(swapBytes == 0 ? "IDLE" : "USED")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(swapBytes == 0 ? TE.oledMuted : TE.ochre)
                    }
                    Text(model.readings?.swapUsed.map(Self.memory) ?? "—")
                        .font(.system(size: 18, weight: .bold, design: .monospaced))
                        .foregroundStyle(TE.oledInk)
                        .monospacedDigit()
                    LCDMeterBar(fraction: swapRatio, tint: TE.blue, cells: 14, height: 6, spacing: 2, onDarkOLED: true)
                }
                .frame(width: 148)

                oledVerticalSeparator

                // Module 4: Thermal Scale
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("THERMAL")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(TE.oledMuted)
                        Spacer()
                        HardwareLED(isOn: true, color: thermal.tint, size: 6)
                    }
                    Text(thermal.text)
                        .font(.system(size: 18, weight: .bold, design: .monospaced))
                        .foregroundStyle(TE.oledInk)
                    LCDMeterBar(fraction: thermal.ratio, tint: thermal.tint, cells: 14, height: 6, spacing: 2, onDarkOLED: true)
                }
                .frame(width: 148)
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 12)
    }

    private var oledVerticalSeparator: some View {
        Rectangle()
            .fill(Color.white.opacity(0.12))
            .frame(width: 1, height: 54)
    }

    private var pressure: (text: String, ratio: Double, tint: Color) {
        switch model.readings?.pressure {
        case .normal: ("正常", 0.25, TE.ledGreen)
        case .warning: ("偏高", 0.68, TE.ochre)
        case .critical: ("很高", 0.96, TE.ledRed)
        case nil: ("—", 0, TE.oledMuted)
        }
    }

    private var thermal: (text: String, ratio: Double, tint: Color) {
        switch model.readings?.thermal {
        case .nominal: ("正常", 0.22, TE.ledGreen)
        case .fair: ("温热", 0.48, TE.blue)
        case .serious: ("偏高", 0.78, TE.ochre)
        case .critical: ("过高", 1.00, TE.ledRed)
        default: ("—", 0, TE.oledMuted)
        }
    }

    // MARK: - Section 1: 2x3 Physical Rocker Switch Maintenance Bank

    private var repairs: some View {
        VStack(spacing: 0) {
            advisory
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(SystemRepair.allCases, id: \.self) { job in
                        RepairModuleSwitch(
                            job: job,
                            selected: model.selected.contains(job),
                            result: model.results[job],
                            disabled: model.inProgress != nil
                        ) {
                            if model.selected.contains(job) { model.selected.remove(job) }
                            else { model.selected.insert(job) }
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.hidden)

            HardwareSeam()

            HStack(spacing: 12) {
                Text(model.summary)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(TE.inkSecondary)
                Spacer()
                if model.inProgress != nil {
                    stopButton
                } else {
                    if !model.selected.isEmpty {
                        Button("重置开关") { model.selected.removeAll() }
                            .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                    }
                    Button("运行所选任务…") { confirmation = .batch(model.orderedSelection) }
                        .buttonStyle(TactileKeyButtonStyle(tone: .orange, compact: true))
                        .disabled(model.selected.isEmpty || workspace.busy || workspace.protectionError ||
                                  model.readings?.thermal == .critical)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .background(TE.chassisBottom)
        }
    }

    @ViewBuilder private var advisory: some View {
        if model.readings?.thermal == .critical {
            HStack(spacing: 8) {
                Image(systemName: "thermometer.high").foregroundStyle(.white)
                Text("Mac 温度过高。请先减少负载，降温后再刷新。")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(TE.ledRed, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(.horizontal, 22)
            .padding(.bottom, 8)
        } else if model.readings?.pressure == .critical || model.readings?.pressure == .warning {
            HStack(spacing: 10) {
                Image(systemName: "memorychip").foregroundStyle(TE.orange)
                Text("内存压力偏高。可先保存工作，退出闲置应用。")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(TE.ink)
                Spacer()
                Button("查看应用占用") { model.section = .consumers }
                    .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                    .disabled(model.inProgress != nil)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(TE.ochre.opacity(0.18), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(TE.ochre.opacity(0.45)))
            .padding(.horizontal, 22)
            .padding(.bottom, 8)
        }
    }

    private var stopButton: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Button("停止") { model.stop() }
                .buttonStyle(TactileKeyButtonStyle(tone: .charcoal, compact: true))
                .help("停止等待，并取消后续任务。已发送的请求可能生效。")
        }
    }

    // MARK: - Section 2: Application Consumers

    private var sortedApps: [ApplicationLoad] {
        let items = model.readings?.apps ?? []
        return items.sorted { lhs, rhs in
            let asc: Bool
            switch sortColumn {
            case .name: asc = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .cpu: asc = (lhs.cpuPercent ?? -1) < (rhs.cpuPercent ?? -1)
            case .memory: asc = lhs.footprint < rhs.footprint
            }
            return sortAscending ? asc : !asc
        }
    }

    private var applications: some View {
        let apps = sortedApps
        let maxFootprint = max(UInt64(1), apps.map(\.footprint).max() ?? 1)

        return VStack(spacing: 0) {
            if let message = model.inProgress ?? model.lastExit {
                HStack(spacing: 10) {
                    Text(message).font(.system(size: 12)).foregroundStyle(TE.inkSecondary).lineLimit(2)
                    Spacer()
                    if model.inProgress != nil { stopButton }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 6)
            }

            HStack(spacing: 12) {
                sortHeader("应用", column: .name)
                Spacer()
                sortHeader("CPU", column: .cpu).frame(width: 82, alignment: .trailing)
                sortHeader("内存", column: .memory).frame(width: 158, alignment: .trailing)
                Text("操作")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(TE.inkMuted)
                    .frame(width: 68, alignment: .trailing)
            }
            .padding(.horizontal, 34)
            .padding(.bottom, 6)

            if apps.isEmpty && !model.isReading {
                VStack(spacing: 8) {
                    Image(systemName: "macwindow").font(.system(size: 26, weight: .light)).foregroundStyle(TE.inkMuted)
                    Text("暂无可读取的应用").font(.system(size: 13)).foregroundStyle(TE.inkSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(apps) { item in
                            ConsumerRow(
                                item: item,
                                memoryFraction: Double(item.footprint) / Double(maxFootprint),
                                disabled: item.protection != nil || workspace.busy || workspace.protectionError || model.isReading
                            ) {
                                confirmation = .quit(item)
                            }
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 10)
                }
                .scrollIndicators(.hidden)
            }

            HardwareSeam()

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("统计应用及可识别的辅助进程 · CPU 100% 表示占满单核")
                    if let count = model.readings?.unreadable, count > 0 {
                        Text("有 \(count) 个应用无法读取。")
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(TE.inkSecondary)
                Spacer()
                Button("打开活动监视器") {
                    NSWorkspace.shared.open(URL(filePath: "/System/Applications/Utilities/Activity Monitor.app"))
                }
                .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .background(TE.chassisBottom)
        }
    }

    private func sortHeader(_ title: String, column: AppSort) -> some View {
        let active = sortColumn == column
        return Button {
            if sortColumn == column { sortAscending.toggle() }
            else {
                sortColumn = column
                sortAscending = (column == .name)
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                if active {
                    Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                }
            }
            .font(.system(size: 11, weight: active ? .bold : .medium))
            .foregroundStyle(active ? TE.orange : TE.inkMuted)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Section 3: Startup & Background Configurations

    private var startup: some View {
        let filter = model.startupFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries = model.startup?.entries.filter {
            filter.isEmpty || $0.label.localizedCaseInsensitiveContains(filter)
                || $0.file.lastPathComponent.localizedCaseInsensitiveContains(filter)
        } ?? []

        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                HardwareSearchField(placeholder: "搜索启动配置", text: $model.startupFilter)
                    .frame(maxWidth: 260)
                Spacer()
                Button("管理登录项与后台活动…") { SMAppService.openSystemSettingsLoginItems() }
                    .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 10)

            HardwareSeam()

            if entries.isEmpty && !model.isReading {
                VStack(spacing: 8) {
                    Image(systemName: "macwindow").font(.system(size: 26, weight: .light)).foregroundStyle(TE.inkMuted)
                    Text(filter.isEmpty ? "未发现可显示的启动配置" : "没有匹配的配置")
                        .font(.system(size: 13)).foregroundStyle(TE.inkSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(entries) { entry in
                            StartupEntryRow(entry: entry)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                }
                .scrollIndicators(.hidden)
            }

            HardwareSeam()

            HStack {
                Text("仅核查启动代理与后台服务配置文件；实际启用状态请在系统设置中管理。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(TE.inkSecondary)
                Spacer()
                if model.startup?.partial == true {
                    SilkscreenBadge(text: "PARTIAL", tint: TE.orange, filled: true)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .background(TE.chassisBottom)
        }
    }

    fileprivate static func percent(_ amount: Double) -> String {
        amount.formatted(.number.precision(.fractionLength(1))) + "%"
    }

    fileprivate static func memory(_ bytes: UInt64) -> String {
        if bytes == 0 { return "0 B" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .memory)
    }
}

// MARK: - Subviews

private struct RepairModuleSwitch: View {
    let job: SystemRepair
    let selected: Bool
    let result: MaintenanceOutcome?
    let disabled: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HardwareCard(padding: 14, radius: 11, active: selected) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .center, spacing: 9) {
                        HardwareLED(isOn: selected, color: TE.orange, size: 6.5)
                        Text(job.code)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(TE.inkMuted)
                        Image(systemName: job.symbol)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(selected ? TE.orange : TE.inkSecondary)
                        Text(job.title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(TE.ink)
                        Spacer()
                        PhysicalRockerSwitch(isOn: selected, disabled: disabled)
                    }

                    Text(job.hint)
                        .font(.system(size: 11.5))
                        .foregroundStyle(TE.inkSecondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    if let result {
                        let tint: Color = result.status == .complete ? TE.sage : (result.status == .skipped ? TE.inkSecondary : TE.orange)
                        SilkscreenBadge(text: result.detail, tint: tint)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

private struct ConsumerRow: View {
    let item: ApplicationLoad
    let memoryFraction: Double
    let disabled: Bool
    let onQuit: () -> Void

    var body: some View {
        HardwareCard(padding: 11, radius: 9) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TE.ink)
                        .lineLimit(1)
                    Text("PID \(item.id) · 含 \(item.helperCount) 个辅助进程")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(TE.inkMuted)
                        .monospacedDigit()
                }
                .help("\(item.location.path)\nPID \(item.id) · 已计入 \(item.helperCount) 个辅助进程")

                Spacer(minLength: 8)

                Text(item.cpuPercent.map(MaintenancePage.percent) ?? "—")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle((item.cpuPercent ?? 0) > 60 ? TE.orange : TE.inkSecondary)
                    .monospacedDigit()
                    .frame(width: 82, alignment: .trailing)

                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.black.opacity(0.10)).frame(width: 64, height: 5)
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2).fill(TE.blue)
                                .frame(width: max(3, 64 * min(1, memoryFraction)))
                        }
                    Text(MaintenancePage.memory(item.footprint))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(TE.ink)
                        .monospacedDigit()
                        .frame(width: 84, alignment: .trailing)
                }

                Button("退出…", action: onQuit)
                    .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                    .frame(width: 68, alignment: .trailing)
                    .disabled(disabled)
                    .help(item.protection ?? "请求正常退出")
            }
        }
    }
}

private struct StartupEntryRow: View {
    let entry: StartupInventory.Entry

    var body: some View {
        HardwareCard(padding: 11, radius: 9) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(entry.label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TE.ink)
                        .lineLimit(1).truncationMode(.middle)
                    Text(entry.file.path.shortPath)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(TE.inkMuted)
                        .lineLimit(1).truncationMode(.middle)
                }
                .help("\(entry.label)\n\(entry.file.path)")

                Spacer(minLength: 8)

                SilkscreenBadge(text: entry.source.rawValue, tint: TE.inkSecondary)
                SilkscreenBadge(
                    text: entry.check.rawValue,
                    tint: entry.check == .missing ? TE.orange : TE.sage
                )

                Button("在访达中显示", systemImage: "magnifyingglass") {
                    NSWorkspace.shared.activateFileViewerSelecting([entry.file])
                }
                .labelStyle(.iconOnly)
                .buttonStyle(HardwareIconKeyStyle(size: 26))
                .disabled(entry.check == .unreadable)
                .help("在访达中显示配置文件")
            }
        }
    }
}
