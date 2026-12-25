import CleanupKit
import SwiftUI

struct SmartHome: View {
    static let backdrop = TE.chassisTop

    let model: ReviewModel
    let showDetails: () -> Void
    @Environment(Workspace.self) private var workspace
    @Environment(\.scenePhase) private var scenePhase
    @State private var volume: Volume?
    @State private var surface: DiskSurface?
    @State private var focusedKind: DiskSurface.Kind?

    private struct Refresh: Equatable {
        let phase: ScenePhase
        let scanning: Bool
        let clearing: Bool
        let pins: [String]
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let hasDock = (surface?.sectors.count ?? 0) > 2 && height >= 520
            let platterBox = max(230, min(468, width * 0.46, height * (hasDock ? 0.74 : 0.80)))
            let extra = model.index == nil ? 0 : min(56, width * 0.042)

            VStack(spacing: 0) {
                HStack(spacing: min(54, width * 0.045) - extra * 0.4) {
                    #if CLEANUPVIEW_SAMPLE
                    let analyzeSector: (() -> Void)? = nil
                    #else
                    let analyzeSector: (() -> Void)? = { workspace.selectModule(.files) }
                    #endif
                    DiskPlatter(
                        usage: volume?.usage,
                        surface: surface,
                        scanning: model.scanning,
                        showingResults: model.index != nil,
                        externalFocus: $focusedKind,
                        openScope: { workspace.panel = .scanScope },
                        openAnalysis: analyzeSector
                    )
                    .frame(width: platterBox, height: platterBox)

                    Group {
                        if model.scanning {
                            ScanProgressPage(model: model)
                        } else if model.index != nil {
                            SmartScanResults(model: model, showDetails: showDetails)
                                .frame(maxHeight: min(600, height - (hasDock ? 82 : 42)))
                        } else {
                            controls(compact: height < 510)
                        }
                    }
                    .frame(width: min(338, width * 0.34) + 1.8 * extra)
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if hasDock, let sectors = surface?.sectors, !model.scanning {
                    SectorTactileDock(sectors: sectors, focused: $focusedKind) { kind in
                        #if CLEANUPVIEW_SAMPLE
                        workspace.panel = .scanScope
                        #else
                        if case .files = kind { workspace.selectModule(.files) }
                        else { workspace.panel = .scanScope }
                        #endif
                    }
                    .padding(.bottom, 16)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: Refresh(phase: scenePhase, scanning: workspace.files.scanning,
                          clearing: workspace.clearingIndex, pins: workspace.protectedPaths)) {
            if workspace.clearingIndex {
                surface = nil
                return
            }
            #if CLEANUPVIEW_SAMPLE
            let snapshot = Volume(name: "示例磁盘", available: 320_000_000_000, capacity: 1_000_000_000_000)
            volume = snapshot
            let profile = SampleDisk.profile
            #else
            let snapshot = await Task.detached(priority: .utility) { Volume.current() }.value
            guard !Task.isCancelled else { return }
            volume = snapshot
            guard let snapshot else {
                surface = nil
                return
            }
            let profile = await workspace.files.homeProfile(pins: workspace.protectedPaths)
            #endif
            guard !Task.isCancelled else { return }
            let map = await Task.detached(priority: .userInitiated) {
                DiskSurface(capacity: snapshot.capacity, available: snapshot.available, profile: profile)
            }.value
            if !Task.isCancelled { surface = map }
        }
    }

    /// Teenage Engineering OP-1 Field style right control stack:
    /// Flush All-Glass Black OLED Readout + Bold Signal-Orange Mechanical Keycap + Tactile Scope Key
    private func controls(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 14 : 18) {
            // Flush All-Glass Black OLED Display Screen
            FlushOLEDWindow(padding: 18, radius: 13) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("VOLUME // BOOT")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(TE.orange)
                        Spacer()
                        Text("READ-ONLY")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(TE.oledMuted)
                    }

                    Text(volume?.name ?? "本机磁盘")
                        .font(.system(size: compact ? 22 : 25, weight: .semibold, design: .monospaced))
                        .foregroundStyle(TE.oledInk)
                        .lineLimit(1).truncationMode(.middle)

                    if let volume {
                        LCDMeterBar(
                            fraction: volume.usage,
                            tint: volume.usage > 0.9 ? TE.ledRed : TE.orange,
                            cells: 26,
                            height: 8,
                            spacing: 2,
                            onDarkOLED: true
                        )
                    }

                    HStack(alignment: .firstTextBaseline) {
                        Text(summary)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(TE.oledDim)
                            .monospacedDigit()
                            .lineLimit(1)
                        Spacer()
                        Text("\(model.areas.count + model.projects.count) 项范围")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(TE.oledInk.opacity(0.8))
                            .monospacedDigit()
                    }
                }
            }

            // Physical Mechanical Key Deck
            VStack(spacing: 10) {
                Button {
                    model.start(workspace)
                } label: {
                    HStack(spacing: 9) {
                        Circle()
                            .fill(.white)
                            .frame(width: 7, height: 7)
                        Text("开始扫描")
                            .font(.system(size: 14.5, weight: .bold))
                        Spacer()
                        Text("SCAN")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(TactileKeyButtonStyle(tone: .orange))
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canStart || workspace.busy || workspace.panel != nil)
                .help("扫描只读取文件信息，移除前可逐项检查。")

                Button {
                    workspace.panel = .scanScope
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("扫描范围设置")
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Text("\(model.areas.count + model.projects.count) 项")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(TE.inkSecondary)
                            .monospacedDigit()
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(TactileKeyButtonStyle(tone: .white))
            }

            // Subtle silkscreen technical legend under keys
            HStack {
                Text("MOD.01 SMART CLEAN")
                Spacer()
                Text("NO AUTO-DELETE")
            }
            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
            .foregroundStyle(TE.inkMuted)
            .padding(.horizontal, 4)
        }
    }

    private var summary: String {
        if workspace.scanning != nil { return "正在分析文件，请等待完成或停止。" }
        if !model.canStart { return "请先选择扫描范围" }
        guard let volume else { return "—" }
        return "\(diskSize(volume.available)) 可用 · 共 \(diskSize(volume.capacity))"
    }

    private struct Volume: Sendable {
        let name: String
        let available: Int64
        let capacity: Int64
        var usage: Double { 1 - Double(available) / Double(capacity) }

        nonisolated static func current() -> Volume? {
            let home = FileManager.default.homeDirectoryForCurrentUser
            guard let info = try? home.resourceValues(forKeys: [
                .volumeNameKey, .volumeAvailableCapacityKey, .volumeTotalCapacityKey
            ]), let total = info.volumeTotalCapacity, let free = info.volumeAvailableCapacity,
                  total > 0, free >= 0 else { return nil }
            return Volume(name: info.volumeName ?? "本机磁盘", available: Int64(min(total, free)),
                          capacity: Int64(total))
        }
    }
}

/// Tactile Hardware Sector Legend Keys — hovering swings the HDD actuator arm to read that sector!
private struct SectorTactileDock: View {
    let sectors: [DiskSurface.Sector]
    @Binding var focused: DiskSurface.Kind?
    let onTap: (DiskSurface.Kind) -> Void

    var body: some View {
        let ordered = sectors.sorted { lhs, rhs in
            if lhs.kind == .available { return false }
            if rhs.kind == .available { return true }
            return lhs.bytes > rhs.bytes
        }
        HStack(spacing: 5) {
            ForEach(ordered, id: \.kind) { sector in
                let active = focused == sector.kind
                let color = sector.kind.fieldColor
                Button {
                    onTap(sector.kind)
                } label: {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(color)
                            .frame(width: 8, height: 8)
                            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color.black.opacity(0.22), lineWidth: 0.6))
                        Text(sector.kind.title)
                            .font(.system(size: 11.5, weight: active ? .bold : .medium))
                            .foregroundStyle(active ? .white : TE.ink)
                        Text(diskSize(sector.bytes))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(active ? Color.white.opacity(0.75) : TE.inkSecondary)
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(
                                active
                                    ? LinearGradient(colors: [TE.keycapDarkTop, TE.keycapDarkBottom], startPoint: .top, endPoint: .bottom)
                                    : LinearGradient(colors: [TE.keycapTop, TE.keycapBottom], startPoint: .top, endPoint: .bottom)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(active ? Color.black.opacity(0.5) : Color.black.opacity(0.14), lineWidth: 0.85)
                    )
                    .shadow(color: Color.black.opacity(0.09), radius: 1.5, y: 1)
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { focused = sector.kind }
                    else if focused == sector.kind { focused = nil }
                }
            }
        }
        .padding(4)
        .background(TE.panelWell, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.black.opacity(0.14), lineWidth: 0.9))
    }
}

struct ScanButtonStyle: ButtonStyle {
    var width: CGFloat = 202
    func makeBody(configuration: Configuration) -> some View {
        TactileKeyButtonStyle(tone: .orange, minWidth: width).makeBody(configuration: configuration)
    }
}
