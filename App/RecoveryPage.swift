import AppKit
import CleanupKit
import SwiftUI

struct RecoveryPage: View {
    let store: RecoveryStore

    @Environment(Workspace.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @State private var history: [RecoveryBatch] = []
    @State private var entries: [RecoveryEntry] = []
    @State private var batch: RecoveryBatch?
    @State private var historyPage = 0
    @State private var detailPage = 0
    @State private var revision = 0
    @State private var isLoading = true
    @State private var error: String?
    @State private var message: String?
    @State private var request: RestoreRequest?
    @State private var operation: Task<Void, Never>?
    private let size = 50

    private struct RestoreRequest: Identifiable {
        let batch: RecoveryBatch
        var item: RecoveryEntry?
        var id: String { batch.id.uuidString + "/" + String(item?.id ?? 0) }
        var title: String {
            if let item { return "恢复“\(item.original.lastPathComponent)”？" }
            return "恢复这批中的 \(batch.moved) 项？"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if batch != nil {
                    Button("返回操作记录", systemImage: "chevron.left") {
                        batch = nil
                        detailPage = 0
                        reload()
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(HardwareIconKeyStyle(size: 28))
                    .disabled(operation != nil)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(batch?.title ?? "操作记录").font(.system(size: 16, weight: .bold)).foregroundStyle(TE.ink)
                    if let batch {
                        Text(batch.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(TE.inkSecondary)
                    }
                }
                Spacer()
                if let batch, batch.moved > 0, operation == nil {
                    Button("恢复本批次") { request = RestoreRequest(batch: batch) }
                        .buttonStyle(TactileKeyButtonStyle(tone: .orange, compact: true))
                        .disabled(isLoading || workspace.busy || workspace.protectionError || error != nil)
                }
                MachinedScrew(diameter: 10)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 15)

            HardwareSeam()
            content
            HardwareSeam()

            HStack(spacing: 10) {
                if operation != nil {
                    ProgressView().controlSize(.small)
                    Text("正在恢复…").font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Button("停止") { operation?.cancel() }
                        .buttonStyle(TactileKeyButtonStyle(tone: .charcoal, compact: true))
                } else {
                    if error == nil, !isLoading, canAdvance || page > 0 {
                        Button("上一页", systemImage: "chevron.left") { turn(-1) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(HardwareIconKeyStyle(size: 26))
                            .disabled(page == 0)
                        Text("第 \(page + 1) 页")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(TE.inkSecondary)
                            .monospacedDigit()
                        Button("下一页", systemImage: "chevron.right") { turn(1) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(HardwareIconKeyStyle(size: 26))
                            .disabled(!canAdvance)
                    }
                    if let message {
                        Text(message).font(.system(size: 12)).lineLimit(2).foregroundStyle(TE.inkSecondary)
                    } else if batch != nil {
                        Text("清空废纸篓后无法恢复。").font(.system(size: 11.5)).foregroundStyle(TE.inkMuted)
                    }
                    Spacer()
                    Button("完成") { dismiss() }
                        .buttonStyle(TactileKeyButtonStyle(tone: .orange, compact: true))
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 13)
            .background(TE.chassisBottom)
        }
        .frame(width: 630, height: 460)
        .background(AnodizedChassisBackground())
        .preferredColorScheme(.light)
        .interactiveDismissDisabled(operation != nil)
        .task(id: revision) { await load() }
        .alert(item: $request) { request in
            Alert(title: Text(request.title), message: Text("项目将移回原位置。已有同名项目时会跳过。"),
                  primaryButton: .default(Text("恢复")) { restore(request) },
                  secondaryButton: .cancel(Text("取消")))
        }
    }

    @ViewBuilder private var content: some View {
        if let error {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 24)).foregroundStyle(TE.orange)
                Text("无法读取操作记录").font(.system(size: 15, weight: .bold))
                Text(error).font(.system(size: 12)).foregroundStyle(TE.inkSecondary)
                Button("重试") { reload() }.buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isLoading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let batch {
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(entries) { item in
                        HardwareCard(padding: 11, radius: 9) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2.5) {
                                    Text(item.original.lastPathComponent)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(TE.ink)
                                        .lineLimit(1).truncationMode(.middle)
                                    Text(item.original.deletingLastPathComponent().path.shortPath)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(TE.inkMuted)
                                        .lineLimit(1).truncationMode(.middle)
                                    if !item.note.isEmpty {
                                        Text(item.note).font(.system(size: 11)).foregroundStyle(TE.inkSecondary)
                                    }
                                }
                                .help(item.original.path)
                                Spacer()
                                switch item.status {
                                case .moved:
                                    Button("恢复") { request = RestoreRequest(batch: batch, item: item) }
                                        .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                                        .disabled(workspace.busy || workspace.protectionError)
                                case .skipped:
                                    SilkscreenBadge(text: "已跳过", tint: TE.inkSecondary)
                                case .restored:
                                    SilkscreenBadge(text: "已恢复", tint: TE.sage, filled: true)
                                case .uncertain:
                                    SilkscreenBadge(text: "待核对", tint: TE.orange, filled: true)
                                }
                            }
                        }
                        .contextMenu {
                            Button("拷贝原路径") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(item.original.path, forType: .string)
                            }
                        }
                    }
                }
                .padding(16)
            }
            .id(page)
        } else if history.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 28, weight: .light)).foregroundStyle(TE.inkMuted)
                Text("暂无操作记录").font(.system(size: 15, weight: .bold)).foregroundStyle(TE.ink)
                Text("通过 CleanupView 移到废纸篓的项目会安全记录在这里，支持原路恢复。")
                    .font(.system(size: 12)).foregroundStyle(TE.inkSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(history.prefix(size)) { item in
                        RecoveryBatchRow(item: item, subtitle: summary(item)) {
                            batch = item
                            detailPage = 0
                            reload()
                        }
                    }
                }
                .padding(16)
            }
            .id(page)
        }
    }

    private var page: Int { batch == nil ? historyPage : detailPage }

    private var canAdvance: Bool {
        if let batch { return (detailPage + 1) * size < batch.total }
        return history.count > size
    }

    private func turn(_ direction: Int) {
        if batch == nil { historyPage += direction } else { detailPage += direction }
        reload()
    }

    private func summary(_ item: RecoveryBatch) -> String {
        var parts: [String] = []
        if item.moved > 0 { parts.append("已移到废纸篓 \(item.moved)") }
        if item.restored > 0 { parts.append("已恢复 \(item.restored)") }
        if item.skipped > 0 { parts.append("已跳过 \(item.skipped)") }
        if item.uncertain > 0 { parts.append("待核对 \(item.uncertain)") }
        return parts.joined(separator: " · ")
    }

    private func reload(message: String? = nil) {
        self.message = message
        error = nil
        isLoading = true
        revision += 1
    }

    private func load() async {
        let generation = revision
        let selectedID = batch?.id
        do {
            let batches = try await store.history(offset: historyPage * size, limit: size + 1)
            let selected = batches.first { $0.id == selectedID }
            var details = [RecoveryEntry]()
            if let selected {
                details = try await store.entries(in: selected.id, offset: detailPage * size, limit: size)
            }
            guard !Task.isCancelled, revision == generation else { return }
            entries = details
            batch = selected
            history = batches
        } catch {
            guard !Task.isCancelled, revision == generation else { return }
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    private func restore(_ request: RestoreRequest) {
        guard operation == nil, !workspace.busy, workspace.beginOperation() else { return }
        operation = Task {
            defer {
                workspace.endOperation(filesChanged: true)
                operation = nil
            }
            do {
                let result = try await store.restore(request.batch.id, itemID: request.item?.id)
                reload(message: result.message)
            } catch {
                reload(message: error.localizedDescription)
            }
        }
    }
}

private struct RecoveryBatchRow: View {
    let item: RecoveryBatch
    let subtitle: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HardwareCard(padding: 12, radius: 10, active: hovered) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2.5) {
                        Text(item.title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(TE.ink)
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(TE.inkSecondary)
                    }
                    Spacer()
                    Text(item.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(TE.inkMuted)
                        .monospacedDigit()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(hovered ? TE.orange : TE.inkMuted)
                }
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
