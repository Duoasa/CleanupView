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
                    .disabled(operation != nil)
                }
                Text(batch?.title ?? "操作记录").font(.headline)
                if let batch {
                    Text(batch.date.formatted(date: .abbreviated, time: .shortened))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let batch, batch.moved > 0, operation == nil {
                    Button("恢复本批次") { request = RestoreRequest(batch: batch) }
                        .disabled(isLoading || workspace.busy || workspace.protectionError || error != nil)
                }
            }
            .padding(16)
            Divider()
            content
            Divider()
            HStack(spacing: 10) {
                if operation != nil {
                    ProgressView().controlSize(.small)
                    Text("正在恢复…")
                    Spacer()
                    Button("停止") { operation?.cancel() }
                } else {
                    if error == nil, !isLoading, canAdvance || page > 0 {
                        Button("上一页", systemImage: "chevron.left") { turn(-1) }
                            .labelStyle(.iconOnly).disabled(page == 0)
                        Text("第 \(page + 1) 页").monospacedDigit()
                        Button("下一页", systemImage: "chevron.right") { turn(1) }
                            .labelStyle(.iconOnly).disabled(!canAdvance)
                    }
                    if let message {
                        Text(message).lineLimit(2).foregroundStyle(.secondary)
                    } else if batch != nil {
                        Text("清空废纸篓后无法恢复。").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
        .frame(width: 610, height: 440)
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
            ContentUnavailableView {
                Label("无法读取操作记录", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("重试") { reload() }
            }
        } else if isLoading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let batch {
            List(entries) { item in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.original.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Text(item.original.deletingLastPathComponent().path)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        if !item.note.isEmpty {
                            Text(item.note).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .help(item.original.path)
                    Spacer()
                    switch item.status {
                    case .moved:
                        Button("恢复") { request = RestoreRequest(batch: batch, item: item) }
                            .disabled(workspace.busy || workspace.protectionError)
                    case .skipped:
                        Text("已跳过").foregroundStyle(.secondary)
                    case .restored:
                        Text("已恢复").foregroundStyle(.secondary)
                    case .uncertain:
                        Text("待核对").foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 4)
                .contextMenu {
                    Button("拷贝原路径") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(item.original.path, forType: .string)
                    }
                }
            }
            .listStyle(.inset)
            .id(page)
        } else if history.isEmpty {
            ContentUnavailableView("暂无操作记录", systemImage: "clock.arrow.circlepath",
                                   description: Text("通过 CleanupView 移到废纸篓的项目会记录在这里。"))
        } else {
            List(history.prefix(size)) { item in
                Button {
                    batch = item
                    detailPage = 0
                    reload()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                            Text(summary(item)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(item.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.inset)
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
