import AppKit
import CleanupKit
import SwiftUI

// The volume's used space includes snapshots and inaccessible storage. Keep it
// separate from the sum of file allocation blocks throughout the scan.
struct StartupCapacity: View {
    private struct Volume: Sendable {
        let name: String
        let capacity: Int64
        let used: Int64
    }

    @State private var volume: Volume?
    @Environment(Workspace.self) private var workspace

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                HardwareLED(isOn: true, color: TE.orange, size: 6)
                Text(volume?.name ?? "启动磁盘")
                    .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(TE.ink)
                    .lineLimit(1).truncationMode(.middle)
            }

            Spacer(minLength: 8)

            if let volume {
                let ratio = Double(volume.used) / Double(max(1, volume.capacity))
                FlushOLEDWindow(padding: 6, radius: 7) {
                    HStack(spacing: 10) {
                        LCDMeterBar(
                            fraction: ratio,
                            tint: ratio > 0.9 ? TE.ledRed : TE.orange,
                            cells: 20,
                            height: 6,
                            spacing: 1.8,
                            onDarkOLED: true
                        )
                        .frame(width: 118)
                        .accessibilityLabel("启动磁盘已用空间")

                        Text("\(diskSize(volume.used)) / \(diskSize(volume.capacity))")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(TE.oledInk)
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .padding(.horizontal, 4)
                }
                .help("磁盘总容量减去当前可用容量，含快照和不可读取的内容。")
            }

            Button("选择文件夹…", systemImage: "folder") { workspace.openFolder() }
                .labelStyle(.iconOnly)
                .buttonStyle(HardwareIconKeyStyle(size: 28))
                .help("单独分析文件夹 ⌘O")
                .disabled(!workspace.canPickFolder)

            if !workspace.files.scanning {
                Button("重新扫描整个 Mac", systemImage: "arrow.clockwise") { workspace.analyzeMac() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(HardwareIconKeyStyle(size: 28))
                    .help("重新扫描整个 Mac ⌘R")
                    .disabled(workspace.busy)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .task(id: workspace.files.scanning) {
            let snapshot = await Task.detached(priority: .utility) { () -> Volume? in
                let url = URL(fileURLWithPath: "/", isDirectory: true)
                guard let usage = try? url.resourceValues(forKeys:
                    [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
                      let capacity = usage.volumeTotalCapacity, let free = usage.volumeAvailableCapacity,
                      capacity > 0, free >= 0 else { return nil }
                return Volume(name: usage.volumeName ?? "启动磁盘", capacity: Int64(capacity),
                              used: Int64(max(0, capacity - free)))
            }.value
            if !Task.isCancelled { volume = snapshot }
        }
    }
}

struct StartupProgress: View {
    let model: ReviewModel
    let session: StartupSession
    @Environment(Workspace.self) private var workspace

    var body: some View {
        VStack(spacing: 0) {
            navigation
            HStack {
                MechanicalSegmentedControl(
                    options: StartupSession.Tab.allCases,
                    selection: Binding(get: { session.tab }, set: session.select),
                    label: \.rawValue
                )
                .disabled(session.sealed)
                Spacer()
                StartupHint(session: session)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 10)
            HardwareSeam()
            if session.tab == .largest {
                StartupLargest(files: session.largest, finished: session.spaceOnly || model.pulse?.spaceReady == true)
            } else {
                StartupDirectory(session: session).id(session.here.id)
            }
            HardwareSeam()
            HStack(spacing: 10) {
                StartupCounter(model: model)
                Spacer()
                if session.spaceOnly {
                    Menu {
                        StartupIndexActions(workspace: workspace)
                        Button("关闭本次结果") { model.invalidate() }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(TE.ink)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(TE.keycapTop))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.black.opacity(0.18), lineWidth: 0.8))
                    .help("扫描选项")

                    Button("重试") { workspace.analyzeMac(forceFull: true) }
                        .buttonStyle(TactileKeyButtonStyle(tone: .orange, compact: true))
                        .disabled(workspace.busy)
                        .keyboardShortcut(.defaultAction)
                        .help("完整重新扫描整个 Mac 并建立文件索引")
                } else {
                    Button("停止扫描") { model.stop() }
                        .buttonStyle(TactileKeyButtonStyle(tone: .charcoal, compact: true))
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(TE.chassisBottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var navigation: some View {
        HStack(spacing: 9) {
            if session.trail.count > 1 || session.tab == .largest {
                Button("返回", systemImage: "chevron.left") {
                    if session.tab == .largest { session.select(.directory) }
                    else { session.back() }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(HardwareIconKeyStyle(size: 28))
                .keyboardShortcut("[")
                .help("返回 ⌘[")
            }
            if session.tab == .directory && session.trail.count > 1 {
                Menu {
                    ForEach(Array(session.trail.enumerated().reversed()), id: \.element.id) { index, place in
                        Button(index == 0 ? "整个 Mac" : place.path.shortPath) {
                            session.back(to: index + 1)
                        }.disabled(place.id == session.here.id)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill").font(.system(size: 12)).foregroundStyle(TE.blue)
                        Text(session.here.title)
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(TE.ink)
                            .lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(TE.inkMuted)
                    }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(maxWidth: 320, alignment: .leading)
                .help(session.here.path)
            } else {
                Label("整个 Mac", systemImage: "internaldrive")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(TE.ink)
            }
            Spacer(minLength: 4)
            if session.spaceOnly {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(TE.orange)
            } else {
                ProgressView().controlSize(.small)
            }
            StartupPhase(model: model, session: session)
        }
        .disabled(session.sealed)
        .frame(minHeight: 28)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }
}

private struct StartupHint: View {
    let session: StartupSession

    var body: some View {
        HStack(spacing: 8) {
            if session.tab == .largest {
                Text("整个 Mac · ≥ 10 MB · 前 50 项")
            } else if session.showingPrevious {
                SilkscreenBadge(text: "上次扫描", tint: TE.inkSecondary, symbol: "clock")
                if session.here.finished || session.frame?.items.isEmpty == false {
                    Button("返回实时结果") { session.showPrevious(false) }
                        .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                }
            } else if session.here.blocked {
                SilkscreenBadge(text: "读取受限", tint: TE.orange, filled: true, symbol: "lock.fill")
            } else {
                if session.here.partial || session.frame?.items.contains(where: \.partial) == true {
                    SilkscreenBadge(text: "部分可读", tint: TE.orange)
                }
                if session.frame?.more == true { Text("预览前 100 项") }
                if session.hasPrevious {
                    Button {
                        session.showPrevious(true)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "clock")
                            Text("上次扫描")
                        }
                    }
                    .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                    .help("只读查看上次扫描时的空间分布")
                }
            }
        }
        .font(.system(size: 11.5, weight: .medium))
        .lineLimit(1)
        .foregroundStyle(TE.inkSecondary)
        .disabled(session.sealed)
    }
}

private struct StartupPhase: View {
    let model: ReviewModel
    let session: StartupSession

    private var label: String {
        if session.spaceOnly { return "文件索引不可用 · 只读空间图" }
        if model.pulse?.spaceReady == true { return "空间统计完成 · 正在更新文件索引" }
        if model.pulse?.indexing == true || session.sealed { return "正在整理索引" }
        if model.pulse?.incremental == true { return "正在更新变动目录" }
        return "正在扫描 · 只读预览"
    }

    var body: some View {
        Text(label).font(.system(size: 11.5, weight: .medium)).foregroundStyle(TE.inkSecondary).lineLimit(1).fixedSize()
    }
}

private struct StartupCounter: View {
    let model: ReviewModel

    private var label: String {
        guard let pulse = model.pulse else { return "正在准备扫描…" }
        if pulse.live?.historical == true { return "正在检查目录变化…" }
        if pulse.incremental == true, pulse.spaceReady != true {
            guard let count = pulse.refreshed else { return "正在检查目录变化…" }
            return "本次已重读 \(count.formatted()) 个目录"
        }
        let bytes = (pulse.partial ? "≥ " : "") + diskSize(pulse.totals.allocated)
        return "\(pulse.totals.files.formatted()) 个文件 · \(bytes)"
    }

    var body: some View {
        Text(label)
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(TE.inkSecondary)
            .lineLimit(1)
            .help("本次整机扫描的进度。跳过其他磁盘和未下载的云端内容。")
    }
}

private struct StartupLargest: View {
    let files: [StartupFile]
    let finished: Bool

    var body: some View {
        if files.isEmpty {
            Text(finished ? "未找到占用至少 10 MB 的文件" : "正在查找占用至少 10 MB 的文件…")
                .font(.system(size: 13))
                .foregroundStyle(TE.inkSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(files.indices, id: \.self) { index in
                        let file = files[index]
                        let path = file.path as NSString
                        HardwareCard(padding: 11, radius: 9) {
                            HStack(spacing: 12) {
                                Image(systemName: "doc.fill")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(TE.inkMuted)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(path.lastPathComponent)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(TE.ink)
                                        .lineLimit(1).truncationMode(.middle)
                                    Text(path.deletingLastPathComponent.shortPath)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(TE.inkSecondary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                                Spacer(minLength: 8)
                                Text(diskSize(file.bytes))
                                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(TE.ink)
                                    .monospacedDigit()
                                    .fixedSize()
                            }
                        }
                        .help(file.path)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
        }
    }
}

extension String {
    var analysisName: String { self == "System/Volumes/Data" ? "其他数据" : self }
}

extension IndexedItem {
    var sizeLabel: String {
        if isFolder && !canBrowse { return "无法读取" }
        return (partial ? "≥ " : "") + diskSize(allocated)
    }
}

/// Iconic Teenage Engineering / Braun Field industrial matte block palette (OP-1 / EP-133 inspired).
func mapColor(_ index: Int) -> Color {
    let palette: [Color] = [
        Color(red: 0.165, green: 0.172, blue: 0.185), // Matte Charcoal Keycap
        TE.orange,                                     // TE Signal Orange
        TE.blue,                                       // Field Cobalt Blue
        TE.ochre,                                      // Field Ochre Yellow
        TE.sage,                                       // Field Industrial Sage
        Color(red: 0.42, green: 0.43, blue: 0.45),     // Warm Slate
        Color(red: 0.58, green: 0.575, blue: 0.555),   // Deep Anodized Pewter (keeps crisp white contrast)
    ]
    return palette[index % palette.count]
}

/// Tactile molded matte industrial keycap tile for the Space Map (EP-133 / Dieter Rams inspired).
struct SpaceCell: View {
    let title: String
    let bytes: Int64
    let rect: CGRect
    let color: Color
    let partial: Bool
    let highlight: Bool
    var share: Double? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let radius = min(10, rect.width * 0.12, rect.height * 0.12)
        let skirtDepth: CGFloat = rect.height > 18 ? 2.0 : 0.8
        let faceHeight = max(2, rect.height - skirtDepth)

        ZStack(alignment: .topLeading) {
            // 3D physical molded keycap sidewall skirt (bounded cleanly inside rect.height!)
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color.black.opacity(0.36))
                .frame(width: rect.width, height: rect.height)

            // Matte molded industrial keycap face
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            color.opacity(highlight ? 1.0 : 0.96),
                            color.opacity(highlight ? 0.92 : 0.85),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(
                            highlight ? Color.white.opacity(0.95) : Color.black.opacity(0.26),
                            lineWidth: highlight ? 1.6 : 0.9
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: max(1, radius - 1), style: .continuous)
                        .strokeBorder(
                            LinearGradient(colors: [Color.white.opacity(0.34), .clear], startPoint: .top, endPoint: .bottom),
                            lineWidth: 0.9
                        )
                        .padding(0.9)
                )
                .frame(width: rect.width, height: faceHeight)
                .offset(y: highlight && !reduceMotion ? skirtDepth * 0.65 : 0)

            if rect.width > 64 && rect.height > 30 {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(title)
                            .font(.system(size: rect.width > 200 ? 14 : 12, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1).truncationMode(.middle)
                        if let share, share >= 0.01, rect.width > 125, rect.height > 44 {
                            Spacer(minLength: 4)
                            Text(share.formatted(.percent.precision(.fractionLength(0))))
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.78))
                                .monospacedDigit()
                        }
                    }
                    if rect.height > 54 {
                        Text((partial ? "≥ " : "") + diskSize(bytes))
                            .font(.system(size: rect.width > 200 ? 12 : 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.84))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
                .padding(11)
                .frame(maxWidth: rect.width, alignment: .leading)
                .offset(y: highlight && !reduceMotion ? skirtDepth * 0.65 : 0)
                .clipped()
            }
        }
        .frame(width: rect.width, height: rect.height)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: highlight)
    }
}
