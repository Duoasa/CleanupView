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
            Label(volume?.name ?? "启动磁盘", systemImage: "internaldrive.fill")
                .font(.headline).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            if let volume {
                ProgressView(value: Double(volume.used), total: Double(volume.capacity))
                    .progressViewStyle(.linear)
                    .frame(minWidth: 54, idealWidth: 115, maxWidth: 150)
                    .accessibilityLabel("启动磁盘已用空间")
                Text("已用 \(diskSize(volume.used)) / \(diskSize(volume.capacity))")
                    .foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
                    .help("磁盘总容量减去当前可用容量，含快照和不可读取的内容。")
            }
            Button("选择文件夹…", systemImage: "folder") { workspace.openFolder() }
                .labelStyle(.iconOnly).help("单独分析文件夹 ⌘O")
                .disabled(!workspace.canPickFolder)
            if !workspace.files.scanning {
                Button("重新扫描整个 Mac", systemImage: "arrow.clockwise") { workspace.analyzeMac() }
                    .labelStyle(.iconOnly).help("重新扫描整个 Mac ⌘R")
                    .disabled(workspace.busy)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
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
                Picker("范围", selection: Binding(get: { session.tab }, set: session.select)) {
                    ForEach(StartupSession.Tab.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().disabled(session.sealed)
                Spacer()
                StartupHint(session: session)
            }
            .padding(.horizontal, 18).padding(.bottom, 12)
            Divider()
            if session.tab == .largest {
                StartupLargest(files: session.largest, finished: session.spaceOnly || model.pulse?.spaceReady == true)
            } else {
                StartupDirectory(session: session).id(session.here.id)
            }
            Divider()
            HStack(spacing: 10) {
                StartupCounter(model: model)
                Spacer()
                if session.spaceOnly {
                    Menu("扫描选项", systemImage: "ellipsis.circle") {
                        StartupIndexActions(workspace: workspace)
                        Button("关闭本次结果") { model.invalidate() }
                    }.labelStyle(.iconOnly).fixedSize()
                    Button("重试") { workspace.analyzeMac(forceFull: true) }
                        .disabled(workspace.busy).keyboardShortcut(.defaultAction)
                        .help("完整重新扫描整个 Mac 并建立文件索引")
                } else {
                    Button("停止扫描") { model.stop() }.keyboardShortcut(.cancelAction)
                }
            }.padding(.horizontal, 18).padding(.vertical, 14)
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
                .labelStyle(.iconOnly).keyboardShortcut("[").help("返回 ⌘[")
            }
            if session.tab == .directory && session.trail.count > 1 {
                Menu {
                    ForEach(Array(session.trail.enumerated().reversed()), id: \.element.id) { index, place in
                        Button(index == 0 ? "整个 Mac" : place.path.shortPath) {
                            session.back(to: index + 1)
                        }.disabled(place.id == session.here.id)
                    }
                } label: {
                    Label(session.here.title, systemImage: "folder")
                        .lineLimit(1).truncationMode(.middle)
                }
                .menuStyle(.borderlessButton).frame(maxWidth: 320, alignment: .leading)
                .help(session.here.path)
            } else {
                Label("整个 Mac", systemImage: "internaldrive")
            }
            Spacer(minLength: 4)
            if session.spaceOnly {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
            StartupPhase(model: model, session: session)
        }
        .disabled(session.sealed)
        .frame(minHeight: 26)
        .padding(.horizontal, 18).padding(.vertical, 12)
    }
}

private struct StartupHint: View {
    let session: StartupSession

    var body: some View {
        HStack(spacing: 12) {
            if session.tab == .largest {
                Text("整个 Mac · ≥ 10 MB · 前 50 项")
            } else if session.showingPrevious {
                Label("上次扫描", systemImage: "clock")
                if session.here.finished || session.frame?.items.isEmpty == false {
                    Button("返回实时结果") { session.showPrevious(false) }
                }
            } else if session.here.blocked {
                Label("读取受限", systemImage: "lock")
            } else {
                if session.here.partial || session.frame?.items.contains(where: \.partial) == true {
                    Text("部分可读")
                }
                if session.frame?.more == true { Text("预览前 100 项") }
                if session.hasPrevious {
                    Button("上次扫描", systemImage: "clock") { session.showPrevious(true) }
                        .help("只读查看上次扫描时的空间分布")
                }
            }
        }
        .lineLimit(1).foregroundStyle(.secondary).buttonStyle(.link).disabled(session.sealed)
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
        Text(label).foregroundStyle(.secondary).lineLimit(1).fixedSize()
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
            .monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            .help("本次整机扫描的进度。跳过其他磁盘和未下载的云端内容。")
    }
}

private struct StartupLargest: View {
    let files: [StartupFile]
    let finished: Bool

    var body: some View {
        if files.isEmpty {
            Text(finished ? "未找到占用至少 10 MB 的文件" : "正在查找占用至少 10 MB 的文件…")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(files.indices, id: \.self) { index in
                        let file = files[index]
                        let path = file.path as NSString
                        HStack(spacing: 10) {
                            Image(systemName: "doc").foregroundStyle(.secondary).frame(width: 16)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(path.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Text(path.deletingLastPathComponent.shortPath)
                                    .font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 8)
                            Text(diskSize(file.bytes)).monospacedDigit().fixedSize()
                        }
                        .padding(.horizontal, 18).frame(height: 48)
                        .overlay(alignment: .bottom) { Divider().padding(.leading, 44) }
                        .help(file.path)
                    }
                }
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

func mapColor(_ index: Int) -> Color {
    let palette: [Color] = [.blue, .teal, .indigo, .green, .orange, .purple, .cyan]
    return palette[index % palette.count]
}

struct SpaceCell: View {
    let title: String
    let bytes: Int64
    let rect: CGRect
    let color: Color
    let partial: Bool
    let highlight: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: min(8, rect.width * 0.12, rect.height * 0.12))
            .fill(color.opacity(highlight ? 0.43 : 0.23))
            .frame(width: rect.width, height: rect.height)
            .overlay(alignment: .topLeading) {
                if rect.width > 64 && rect.height > 30 {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                        if rect.height > 54 {
                            Text((partial ? "≥ " : "") + diskSize(bytes))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .padding(8).frame(maxWidth: rect.width, alignment: .leading).clipped()
                }
            }
    }
}
