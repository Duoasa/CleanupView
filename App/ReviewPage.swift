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
                HardwareSeam()
            }
            if let page = model.smartPage {
                let detailsOpen = page == .category || page == .review
                SmartHome(model: model) { details = true }
                    .opacity(detailsOpen ? 0 : 1)
                    .disabled(detailsOpen)
                    .allowsHitTesting(!detailsOpen)
                    .accessibilityHidden(detailsOpen)
                    .overlay {
                        if detailsOpen { inventory }
                    }
            } else if model.moving {
                movingProgress
            } else if let session = model.startup {
                StartupProgress(model: model, session: session)
            } else if model.scanning {
                ScanProgressPage(model: model)
            } else if let result = model.result {
                operationResult(result)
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
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(TE.orange, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .background(TE.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(14)
                    .allowsHitTesting(false)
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

    private var movingProgress: some View {
        let ratio = Double(model.processed) / Double(max(1, model.total.count))
        return VStack(spacing: 16) {
            FlushOLEDWindow(padding: 24, radius: 14) {
                VStack(spacing: 14) {
                    HStack {
                        HardwareLED(isOn: true, color: TE.orange, size: 7)
                        Text("MOVING TO TRASH")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(TE.orange)
                        Spacer()
                        Text("\(model.processed) / \(model.total.count)")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(TE.oledInk)
                            .monospacedDigit()
                    }
                    Text("正在移到系统废纸篓")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(TE.oledInk)
                    LCDMeterBar(fraction: ratio, tint: TE.orange, cells: 28, height: 8, onDarkOLED: true)
                }
                .frame(width: 300)
            }
            Button("停止") { model.stop() }
                .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func operationResult(_ result: String) -> some View {
        VStack(spacing: 18) {
            FlushOLEDWindow(padding: 26, radius: 14) {
                VStack(spacing: 12) {
                    HStack(spacing: 6) {
                        HardwareLED(isOn: true, color: TE.ledGreen, size: 7)
                        Text("OPERATION COMPLETE")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(TE.ledGreen)
                    }
                    Text("操作完成")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(TE.oledInk)
                    Text(result)
                        .font(.system(size: 12.5))
                        .foregroundStyle(TE.oledDim)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                }
            }
            HStack(spacing: 10) {
                Button("查看操作记录") { workspace.panel = .history }
                    .buttonStyle(TactileKeyButtonStyle(tone: .white))
                Button("完成") { model.invalidate() }
                    .buttonStyle(TactileKeyButtonStyle(tone: .orange, minWidth: 108))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var inventory: some View {
        VStack(spacing: 0) {
            InventoryBrowser(model: model)
            HardwareSeam()
            actionBar
        }
    }

    /// Teenage Engineering File Analysis Landing Deck — miniature schematic HDD + OLED readout + orange keycap
    private var analysisStart: some View {
        VStack(spacing: 20) {
            HStack(spacing: 24) {
                MiniDriveBlueprint()
                    .frame(width: 176, height: 176)

                VStack(alignment: .leading, spacing: 14) {
                    FlushOLEDWindow(padding: 18, radius: 12) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("MOD.04 // SECTOR ANALYZER")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(TE.orange)
                            Text("分析整个 Mac")
                                .font(.system(size: 22, weight: .semibold, design: .monospaced))
                                .foregroundStyle(TE.oledInk)
                            Text("按真实分配块测绘启动磁盘空间图与大文件排行，也可直接拖入任意本地文件夹。")
                                .font(.system(size: 12))
                                .foregroundStyle(TE.oledDim)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(width: 310, alignment: .leading)
                    }

                    HStack(spacing: 10) {
                        Button("分析整个 Mac") { workspace.analyzeMac() }
                            .buttonStyle(TactileKeyButtonStyle(tone: .orange, minWidth: 168))
                            .keyboardShortcut(.defaultAction)

                        Button("选择文件夹…") { workspace.openFolder() }
                            .buttonStyle(TactileKeyButtonStyle(tone: .white))

                        Menu {
                            StartupIndexActions(workspace: workspace)
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(TE.ink)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .frame(width: 40, height: 42)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(LinearGradient(colors: [TE.keycapTop, TE.keycapBottom], startPoint: .top, endPoint: .bottom))
                        )
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.black.opacity(0.20), lineWidth: 0.85))
                        .shadow(color: Color.black.opacity(0.14), radius: 2.5, y: 2)
                        .help("扫描选项")
                    }
                    .disabled(workspace.busy)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var actionBar: some View {
        HStack(spacing: 12) {
            if let pulse = model.pulse {
                Button {
                    details = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: pulse.partial ? "exclamationmark.triangle.fill" : "info.circle")
                        Text(pulse.partial ? "部分可读" : "扫描详情")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(pulse.partial ? TE.orange : TE.inkSecondary)
                }
                .buttonStyle(.plain)
                .help("覆盖范围、统计和扫描缺口")
            }
            if !model.reviewing {
                Menu {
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
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(TE.ink)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .frame(width: 28, height: 28)
                .background {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color(red: 0.68, green: 0.675, blue: 0.662))
                            .offset(y: 1.6)
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(LinearGradient(colors: [TE.keycapTop, TE.keycapBottom], startPoint: .top, endPoint: .bottom))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.black.opacity(0.20), lineWidth: 0.8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(LinearGradient(colors: [Color.white.opacity(0.85), .clear], startPoint: .top, endPoint: .bottom), lineWidth: 0.7)
                                    .padding(0.7)
                            )
                    }
                }
                .shadow(color: Color.black.opacity(0.12), radius: 2, y: 1)
                .disabled(!model.canEdit)
                .help("更多操作")
            }
            Spacer()
            if model.editing || model.loading { DelayedIndicator() }
            Text("已选 \(model.total.count) 项 · \(diskSize(model.total.bytes))")
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(TE.inkSecondary)
                .monospacedDigit()
                .lineLimit(1)
            if model.reviewing {
                MoveSelectionButton(model: model)
                    .buttonStyle(TactileKeyButtonStyle(tone: .danger, compact: true))
            } else if model.smart {
                Button("完成") { model.back() }
                    .buttonStyle(TactileKeyButtonStyle(tone: .orange, compact: true, minWidth: 82))
                    .disabled(model.editing)
            } else {
                Button("检查所选项") { model.review() }
                    .buttonStyle(TactileKeyButtonStyle(tone: .orange, compact: true))
                    .disabled(model.total.count == 0 || !model.canEdit)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(TE.chassisBottom)
    }
}

/// Miniature CNC Machined-Aluminum Hard Drive Module for the File Analysis start screen.
private struct MiniDriveBlueprint: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.88, green: 0.878, blue: 0.866), Color(red: 0.82, green: 0.818, blue: 0.805)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.black.opacity(0.16), lineWidth: 1))
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [Color.white.opacity(0.85), .clear], startPoint: .top, endPoint: .bottom), lineWidth: 0.9)
                        .padding(0.8)
                )
                .shadow(color: .black.opacity(0.14), radius: 10, y: 4)

            // Recessed cast-metal mini platter cavity
            Circle()
                .fill(Color(white: 0.10))
                .frame(width: 128, height: 128)
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(colors: [Color.black.opacity(0.55), Color.white.opacity(0.75)], startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1.5
                    )
                )
                .offset(x: -4, y: -2)

            // Brushed mirror-chrome anisotropic mini platter + etched grooves + TE Orange rim track
            ZStack {
                Circle()
                    .fill(
                        AngularGradient(
                            gradient: Gradient(stops: [
                                .init(color: Color(white: 0.68), location: 0.00),
                                .init(color: Color(white: 0.98), location: 0.14),
                                .init(color: Color(white: 0.54), location: 0.28),
                                .init(color: Color(white: 0.94), location: 0.44),
                                .init(color: Color(white: 0.72), location: 0.56),
                                .init(color: Color(white: 0.99), location: 0.70),
                                .init(color: Color(white: 0.56), location: 0.84),
                                .init(color: Color(white: 0.68), location: 1.00),
                            ]),
                            center: .center,
                            angle: .degrees(-35)
                        )
                    )
                    .frame(width: 116, height: 116)
                    .shadow(color: .black.opacity(0.5), radius: 5, y: 2)

                ForEach([34.0, 44.0, 52.0], id: \.self) { r in
                    Circle()
                        .strokeBorder(Color.black.opacity(0.11), lineWidth: 0.6)
                        .frame(width: r * 2, height: r * 2)
                }

                Circle()
                    .trim(from: 0.08, to: 0.78)
                    .stroke(TE.orange, style: StrokeStyle(lineWidth: 3.2, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 106, height: 106)

                // Turned 6-bolt spindle collar + flush black glass hub
                Circle()
                    .fill(LinearGradient(colors: [Color(white: 0.90), Color(white: 0.66)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 44, height: 44)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.35), lineWidth: 0.8))
                    .shadow(color: .black.opacity(0.32), radius: 3, y: 1.5)

                ForEach(0..<6, id: \.self) { i in
                    let a = Double(i) * .pi / 3.0
                    Circle()
                        .fill(Color.black.opacity(0.45))
                        .frame(width: 2.8, height: 2.8)
                        .offset(x: cos(a) * 18.5, y: sin(a) * 18.5)
                }

                Circle()
                    .fill(LinearGradient(colors: [TE.oledBg, TE.oledDeep], startPoint: .top, endPoint: .bottom))
                    .frame(width: 30, height: 30)
                    .overlay(Circle().strokeBorder(Color.black, lineWidth: 1))
            }
            .offset(x: -4, y: -2)

            // Miniature CNC tapered actuator arm + orange slider tip + pivot bearing
            Canvas { context, size in
                let pivot = CGPoint(x: size.width * 0.80, y: size.height * 0.80)
                let tip = CGPoint(x: size.width * 0.59, y: size.height * 0.56)
                let dx = tip.x - pivot.x, dy = tip.y - pivot.y
                let len = hypot(dx, dy)
                let nx = -dy / len, ny = dx / len

                var arm = Path()
                arm.move(to: CGPoint(x: pivot.x + nx * 6.5, y: pivot.y + ny * 6.5))
                arm.addLine(to: CGPoint(x: tip.x + nx * 1.8, y: tip.y + ny * 1.8))
                arm.addLine(to: CGPoint(x: tip.x - nx * 1.8, y: tip.y - ny * 1.8))
                arm.addLine(to: CGPoint(x: pivot.x - nx * 6.5, y: pivot.y - ny * 6.5))
                arm.closeSubpath()

                context.fill(arm, with: .color(Color(white: 0.84)))
                context.stroke(arm, with: .color(Color.black.opacity(0.4)), lineWidth: 0.8)

                var head = Path()
                head.move(to: CGPoint(x: tip.x - dx * 0.14, y: tip.y - dy * 0.14))
                head.addLine(to: tip)
                context.stroke(head, with: .color(TE.orange), style: StrokeStyle(lineWidth: 4.5, lineCap: .round))

                let pivotRect = CGRect(x: pivot.x - 11, y: pivot.y - 11, width: 22, height: 22)
                context.fill(Path(ellipseIn: pivotRect), with: .color(Color(white: 0.78)))
                context.stroke(Path(ellipseIn: pivotRect), with: .color(Color.black.opacity(0.38)), lineWidth: 0.9)
                let innerRect = CGRect(x: pivot.x - 5, y: pivot.y - 5, width: 10, height: 10)
                context.fill(Path(ellipseIn: innerRect), with: .color(Color(white: 0.24)))
            }
            .shadow(color: .black.opacity(0.25), radius: 2.5, y: 2)

            VStack {
                HStack {
                    MachinedScrew(diameter: 8, rotation: 10)
                    Spacer()
                    MachinedScrew(diameter: 8, rotation: 40)
                }
                Spacer()
                HStack {
                    MachinedScrew(diameter: 8, rotation: 25)
                    Spacer()
                    MachinedScrew(diameter: 8, rotation: 65)
                }
            }
            .padding(10)
        }
        .accessibilityHidden(true)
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
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("扫描范围设置").font(.system(size: 17, weight: .bold)).foregroundStyle(TE.ink)
                    Text("选择智能清理检查的区域，移除前均可逐项核对。")
                        .font(.system(size: 11.5)).foregroundStyle(TE.inkSecondary)
                }
                Spacer()
                MachinedScrew(diameter: 10)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            HardwareSeam()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(spacing: 6) {
                        ForEach(SmartArea.allCases) { area in
                            let on = areas.contains(area)
                            Button {
                                if on { areas.remove(area) } else { areas.insert(area) }
                            } label: {
                                HardwareCard(padding: 11, radius: 9, active: on) {
                                    HStack(spacing: 12) {
                                        HardwareLED(isOn: on, color: TE.orange, size: 6)
                                        Image(systemName: area.symbol)
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundStyle(on ? TE.ink : TE.inkMuted)
                                            .frame(width: 22)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(area.title)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(TE.ink)
                                            Text(area.detail)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(TE.inkSecondary)
                                        }
                                        Spacer()
                                        HardwareCheckbox(mark: on ? .checked : .unchecked)
                                    }
                                    .contentShape(Rectangle())
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("PROJECT ARTIFACTS · 项目构建和依赖")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(TE.inkMuted)

                        ForEach(projects, id: \.self) { url in
                            HardwareCard(padding: 10, radius: 9) {
                                HStack(spacing: 10) {
                                    Image(systemName: "folder.fill").foregroundStyle(TE.blue)
                                    Text(url.path.shortPath)
                                        .font(.system(size: 12, design: .monospaced))
                                        .truncationMode(.middle).lineLimit(1)
                                    Spacer()
                                    Button("移除", systemImage: "xmark") { projects.removeAll { $0 == url } }
                                        .buttonStyle(HardwareIconKeyStyle(size: 24))
                                        .labelStyle(.iconOnly)
                                }
                            }
                        }

                        Button {
                            workspace.chooseFolder(title: "只统计项目构建产物和依赖", prompt: "添加") { url in
                                if !projects.contains(url) { projects.append(url) }
                            }
                        } label: {
                            Label("添加项目文件夹…", systemImage: "plus")
                        }
                        .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                        #if CLEANUPVIEW_SAMPLE
                        .disabled(true)
                        #endif
                    }
                }
                .padding(20)
            }

            HardwareSeam()

            HStack(spacing: 10) {
                let empty = areas.isEmpty && projects.isEmpty
                let hint = rescan ? "重新扫描会重置本次勾选。" : "扫描只读取文件信息。"
                Text(empty ? "请至少选择一项扫描范围。" : hint)
                    .font(.system(size: 11.5))
                    .foregroundStyle(empty ? TE.orange : TE.inkSecondary)
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                    .keyboardShortcut(.cancelAction)
                Button(rescan ? "重新扫描" : "完成") {
                    let restart = rescan
                    model.areas = areas
                    model.projects = projects
                    dismiss()
                    if restart { model.start(workspace) }
                }
                .buttonStyle(TactileKeyButtonStyle(tone: .orange, compact: true))
                .disabled(empty || (rescan && (workspace.busy || !model.canEdit)))
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 530, height: 520)
        .background(AnodizedChassisBackground())
        .preferredColorScheme(.light)
    }
}

struct ScanProgressPage: View {
    let model: ReviewModel

    var body: some View {
        VStack(alignment: model.smart ? .leading : .center, spacing: 14) {
            FlushOLEDWindow(padding: 18, radius: 13) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        HardwareLED(isOn: true, color: TE.orange, size: 7)
                        Text(model.pulse?.indexing == true ? "INDEXING SECTORS" : "SEEKING TRACKS...")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(TE.orange)
                        Spacer()
                        ProgressView().controlSize(.small).tint(TE.orange)
                    }

                    let value = model.pulse?.totals ?? DiskUsage()
                    HStack(alignment: .firstTextBaseline) {
                        Text(diskSize(value.allocated))
                            .font(.system(size: 24, weight: .bold, design: .monospaced))
                            .foregroundStyle(TE.oledInk)
                            .contentTransition(.numericText())
                        Spacer()
                        Text("\(value.files.formatted()) 文件")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(TE.oledDim)
                    }
                    .monospacedDigit()

                    if let pulse = model.pulse {
                        Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1)
                        VStack(spacing: 6) {
                            if model.smart {
                                let keys = Array(pulse.groups.keys.sorted().prefix(6))
                                if keys.isEmpty {
                                    Text("ENUMERATING TARGET DIRECTORIES...")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(TE.oledMuted)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                } else {
                                    ForEach(keys, id: \.self) { key in
                                        HStack {
                                            Text(key.groupName)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(TE.oledDim)
                                            Spacer()
                                            Text(diskSize(pulse.groups[key]?.allocated ?? 0))
                                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(TE.oledInk)
                                                .monospacedDigit()
                                        }
                                    }
                                }
                            } else {
                                ForEach(pulse.largest.prefix(6), id: \.name) { item in
                                    HStack {
                                        Text(item.name)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(TE.oledDim)
                                            .lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        Text(diskSize(item.bytes))
                                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(TE.oledInk)
                                            .monospacedDigit()
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: model.smart ? .infinity : 360)
            }

            Button("停止扫描") { model.stop() }
                .buttonStyle(TactileKeyButtonStyle(tone: .charcoal))
                .keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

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
