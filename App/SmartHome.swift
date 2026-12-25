import CleanupKit
import SwiftUI

struct SmartHome: View {
    static let backdrop = Color(white: 0.038)

    let model: ReviewModel
    let showDetails: () -> Void
    @Environment(Workspace.self) private var workspace
    @Environment(\.scenePhase) private var scenePhase
    @State private var volume: Volume?
    @State private var surface: DiskSurface?
    @State private var hoveringScope = false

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
            let diameter = max(180, min(510, width * 0.46, height * 0.8))
            // Widen the results around the controls' center without moving the disk.
            let extra = model.index == nil ? 0 : min(56, width * 0.04)
            HStack(spacing: min(100, width * 0.07) - extra) {
                DiskPlatter(usage: volume?.usage, surface: surface, scanning: model.scanning,
                            showingResults: model.index != nil) {
                    workspace.panel = .scanScope
                }
                .frame(width: diameter, height: diameter)

                Group {
                    if model.scanning {
                        ScanProgressPage(model: model)
                    } else if model.index != nil {
                        SmartScanResults(model: model, showDetails: showDetails)
                            .frame(maxHeight: min(640, height - 48))
                    } else {
                        controls(compact: height < 510)
                    }
                }
                .frame(width: min(310, width * 0.30) + 2 * extra)
            }
            .padding(.leading, extra)
            .padding(.bottom, 16)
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

    private func controls(compact: Bool) -> some View {
        VStack(spacing: 0) {
            Text(volume?.name ?? "本机磁盘")
                .font(.system(size: compact ? 23 : 26, weight: .semibold))
                .lineLimit(1).truncationMode(.middle)
            Text(summary)
                .foregroundStyle(.white.opacity(0.65))
                .font(.system(size: 13)).monospacedDigit()
                .padding(.top, 8)

            Button("开始扫描") { model.start(workspace) }
                .buttonStyle(ScanButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canStart || workspace.busy || workspace.panel != nil)
                .help("扫描只读取文件信息，移除前可逐项检查。")
                .padding(.top, compact ? 26 : 32)

            Button {
                workspace.panel = .scanScope
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                    Text("扫描范围")
                    Text("\(model.areas.count + model.projects.count) 项").monospacedDigit()
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(hoveringScope ? 1 : 0.64))
                .padding(.horizontal, 8).frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoveringScope = $0 }
            .padding(.top, 6)
        }
    }

    private var summary: String {
        if workspace.scanning != nil { return "正在分析文件，请等待完成或停止分析。" }
        if !model.canStart { return "请先选择扫描范围" }
        guard let volume else { return " " }
        return "\(diskSize(volume.available)) 可用  ·  共 \(diskSize(volume.capacity))"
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

struct ScanButtonStyle: ButtonStyle {
    var width: CGFloat = 202
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(SmartHome.backdrop)
            .frame(width: width, height: 46)
            .background(.linearGradient(colors: [.white, Color(white: 0.91)],
                                        startPoint: .top, endPoint: .bottom), in: Capsule())
            .shadow(color: .white.opacity(hovered ? 0.14 : 0.06), radius: hovered ? 18 : 11, y: 3)
            .contentShape(Capsule())
            .opacity(!enabled ? 0.38 : configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .onHover { hovered = $0 }
    }
}
