import AppKit
import CleanupKit
import SwiftUI

struct SoftwarePage: View {
    @Bindable var model: SoftwareModel
    @Environment(Workspace.self) private var workspace
    @State private var request: SoftwareRequest?

    private var apps: [SoftwareApp] {
        model.selection.filter { $0.removalIssue == nil && !protected($0.url) }
    }
    private var data: [SoftwareData] {
        (model.relations?.items ?? []).filter {
            $0.restriction == nil && !protected($0.url) && model.checked.contains($0.url)
        }
    }

    var body: some View {
        let visible = model.visible
        VStack(spacing: 0) {
            controls
            Divider()
            if model.rows.isEmpty {
                empty
            } else {
                HSplitView {
                    inventory(visible).frame(minWidth: 208, idealWidth: 248, maxWidth: 340)
                    detail.frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
                }
                .disabled(model.progress != nil)
            }
            Divider()
            actions(count: visible.count)
        }
        .onAppear { model.load() }
        .onDisappear { model.hide() }
        .onChange(of: model.query) { model.filterSelection() }
        .onChange(of: model.filter) { model.filterSelection() }
        .sheet(item: $request) { value in
            SoftwareReview(request: value) {
                model.perform(value, in: workspace)
            }
        }
        .alert("软件卸载", isPresented: Binding(
            get: { model.result != nil }, set: { if !$0 { model.result = nil } }
        )) {
            Button("好") { model.result = nil }
        } message: { Text(model.result ?? "") }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Picker("范围", selection: Binding(get: { model.source }, set: model.switchSource)) {
                ForEach(SoftwareSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            Spacer()
            SoftwareSearch(text: $model.query)
                .frame(minWidth: 110, idealWidth: 176, maxWidth: 210)
            if model.source == .installed {
                Menu("筛选与排序", systemImage: model.filter == .all
                     ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") {
                    Picker("显示", selection: $model.filter) {
                        ForEach(SoftwareFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.inline)
                    Divider()
                    Picker("排序方式", selection: $model.order) {
                        ForEach(SoftwareOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                }
                .labelStyle(.iconOnly)
                .fixedSize()
                .help("\(model.filter.rawValue) · 按\(model.order.rawValue)排序")
            }
            if model.scanning {
                Button("停止扫描", systemImage: "stop.circle") { model.stopScan() }
                    .labelStyle(.iconOnly).help("停止扫描")
            } else {
                Button("刷新", systemImage: "arrow.clockwise") { model.refresh() }
                    .labelStyle(.iconOnly).help("刷新应用和关联项目")
            }
        }
        .disabled(model.progress != nil)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    @ViewBuilder private var empty: some View {
        if model.scanning {
            ProgressView("正在读取应用…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.stopped {
            ContentUnavailableView {
                Label("已停止扫描", systemImage: "stop.circle")
            } description: {
                Text("尚未完成应用列表的读取。")
            } actions: { Button("重新扫描") { model.refresh() } }
        } else if let issue = model.readIssue {
            ContentUnavailableView {
                Label("无法读取应用", systemImage: "exclamationmark.triangle")
            } description: {
                Text(issue)
            } actions: { Button("重试") { model.refresh() } }
        } else if model.source == .discarded {
            ContentUnavailableView("未找到已丢弃的应用", systemImage: "trash",
                                   description: Text("仅检查当前用户废纸篓中的应用包。"))
        } else {
            ContentUnavailableView("未找到应用", systemImage: "square.grid.2x2")
        }
    }

    private func inventory(_ visible: [SoftwareApp]) -> some View {
        List(visible, selection: Binding(get: { model.selected }, set: model.select)) { item in
            HStack(spacing: 9) {
                SoftwareIcon(url: item.url, edge: 29)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).lineLimit(1)
                    Group {
                        if model.source == .discarded { Text(item.version.isEmpty ? item.url.lastPathComponent : item.version) }
                        else if model.order == .opened, item.allocatedBytes != nil {
                            Text(item.lastOpened?.formatted(date: .abbreviated, time: .omitted) ?? "日期未知")
                        }
                        else if let n = item.allocatedBytes { Text(softwareSize(n, partial: item.isPartial)) }
                        else { Text(model.scanning ? "正在计算…" : "待核对") }
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 2)
                if item.isRunning {
                    Image(systemName: "play.circle").foregroundStyle(.secondary).help("运行中")
                } else if item.restriction != nil || protected(item.url) {
                    Image(systemName: "lock").foregroundStyle(.secondary).help(item.restriction ?? "已保护")
                }
            }
            .padding(.vertical, 3)
            .tag(item.url)
            .help(item.url.path)
            .contextMenu {
                Button("在访达中显示", systemImage: "folder") { reveal(item.url) }
                if model.source == .installed, !protected(item.url) {
                    Button("加入保留列表", systemImage: "shield") {
                        workspace.updateExclusions(workspace.protectedPaths + [item.url.path])
                    }.disabled(workspace.busy)
                }
            }
        }
        .listStyle(.inset)
        .overlay {
            if visible.isEmpty {
                VStack(spacing: 8) {
                    Text("没有匹配的应用").foregroundStyle(.secondary)
                    if model.filter != .all && model.source == .installed {
                        Button("显示全部") { model.filter = .all; model.query = "" }.buttonStyle(.link)
                    }
                }
            }
        }
    }

    @ViewBuilder private var detail: some View {
        let selection = model.selection
        if selection.isEmpty {
            ContentUnavailableView("选择应用", systemImage: "app",
                                   description: Text(model.source == .installed
                                    ? "查看关联项目，按住 ⌘ 可多选。"
                                    : "检查已丢弃应用的缓存和日志。"))
        } else if selection.count == 1, let item = selection.first {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    summary(item)
                    Divider()
                    associations(item)
                }
                .padding(20)
            }
            .id(item.url)
        } else if model.source == .discarded {
            ContentUnavailableView("请选择一个应用", systemImage: "app",
                                   description: Text("逐个检查各应用的残留项目。"))
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("已选 \(selection.count) 个应用").font(.title2.weight(.medium))
                Text("批量卸载会保留所有关联数据。").foregroundStyle(.secondary)
                List(selection) { item in
                    HStack {
                        SoftwareIcon(url: item.url, edge: 24)
                        Text(item.name).lineLimit(1)
                        Spacer()
                        if let reason = issue(item) {
                            Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        } else if let n = item.allocatedBytes {
                            Text(softwareSize(n)).monospacedDigit()
                        }
                    }
                    .help(item.url.path)
                }
                .listStyle(.plain)
            }
            .padding(20)
        }
    }

    private func summary(_ item: SoftwareApp) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                SoftwareIcon(url: item.url, edge: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).font(.title2.weight(.medium)).lineLimit(2)
                    HStack(spacing: 10) {
                        if !item.version.isEmpty { Text("版本 \(item.version)").lineLimit(1) }
                        if let n = item.allocatedBytes { Text(softwareSize(n, partial: item.isPartial)).monospacedDigit() }
                    }
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                revealButton(item.url)
            }
            VStack(alignment: .leading, spacing: 4) {
                if let date = item.lastOpened {
                    Text("上次打开 \(date.formatted(date: .abbreviated, time: .omitted))")
                }
                if let id = item.identifier { Text(id).lineLimit(1) }
                Text(item.url.path.shortPath).lineLimit(1).truncationMode(.middle).help(item.url.path)
            }
            .textSelection(.enabled).font(.caption).foregroundStyle(.secondary)
            if let reason = issue(item), item.source == .installed {
                Label(reason, systemImage: item.allocatedBytes == nil && item.restriction == nil ? "clock" : "lock")
                    .foregroundStyle(.secondary).font(.callout)
            }
        }
    }

    @ViewBuilder private func associations(_ app: SoftwareApp) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(model.source == .installed ? "关联项目" : "残留检查").font(.headline)
                Spacer()
                if model.inspecting { ProgressView().controlSize(.small) }
            }
            if let message = model.inspectionIssue {
                Text(message).foregroundStyle(.secondary)
            } else if let linked = model.relations {
                if let note = linked.note, note != app.restriction || app.source == .discarded {
                    Text(note).foregroundStyle(.secondary)
                }
                if linked.items.isEmpty && linked.skipped == 0 {
                    Text("未找到匹配的关联项目。").foregroundStyle(.secondary)
                } else {
                    let selectable = linked.items.filter { $0.restriction == nil && !protected($0.url) }
                    let retained = linked.items.filter { $0.restriction != nil || protected($0.url) }
                    ForEach(selectable) { row in
                        HStack(spacing: 10) {
                            Toggle(row.kind.rawValue, isOn: Binding(
                                get: { model.checked.contains(row.url) },
                                set: { value in
                                    if value { model.checked.insert(row.url) }
                                    else { model.checked.remove(row.url) }
                                }
                            ))
                            .toggleStyle(.checkbox)
                            Spacer()
                            if let size = row.allocatedBytes { Text(softwareSize(size)).monospacedDigit() }
                            revealButton(row.url)
                        }
                        .help(row.url.path)
                    }
                    if !retained.isEmpty {
                        DisclosureGroup("保留 \(retained.count) 项") {
                            retainedRows(retained)
                        }
                    }
                }
                if linked.skipped > 0 { Text("有 \(linked.skipped) 处无法读取。").foregroundStyle(.secondary) }
                if let extra = model.extra {
                    if !extra.items.isEmpty {
                        DisclosureGroup("容器和服务 · 保留 \(extra.items.count) 项") { retainedRows(extra.items) }
                    } else if extra.skipped == 0 {
                        Text("未发现更多关联位置。").foregroundStyle(.secondary)
                    }
                    if extra.skipped > 0 { Text("另有 \(extra.skipped) 处无法读取。").foregroundStyle(.secondary) }
                } else if model.checkingExtra {
                    ProgressView().controlSize(.small)
                } else if app.identifier != nil {
                    Button("检查容器和系统服务") { model.checkAdditionalLocations(app) }
                        .buttonStyle(.link).help("仅核对位置，保留其中的数据")
                }
            }
        }
    }

    private func retainedRows(_ rows: [SoftwareData]) -> some View {
        ForEach(rows) { row in
            HStack(spacing: 8) {
                Text(row.kind.rawValue)
                Spacer()
                Text(row.restriction ?? "已保护").font(.caption)
                    .foregroundStyle(.secondary).lineLimit(2)
                revealButton(row.url)
            }
            .help(row.url.path)
            .padding(.top, 7)
        }
    }

    private func actions(count: Int) -> some View {
        HStack(spacing: 12) {
            if let progress = model.progress {
                ProgressView().controlSize(.small)
                Text(progress).monospacedDigit()
                Spacer()
                Button("停止") { model.stopOperation() }
            } else {
                if model.scanning { ProgressView().controlSize(.small) }
                Text(status(count: count)).lineLimit(1).foregroundStyle(.secondary).monospacedDigit()
                if model.canResume { Button("继续扫描") { model.resume() } }
                Spacer(minLength: 0)
                Group {
                    if !data.isEmpty {
                        Button(model.source == .discarded ? "清理残留…" : "仅清数据…") {
                            request = SoftwareRequest(apps: [], data: data)
                        }
                    }
                    if model.source == .installed {
                        Button(actionTitle) { request = SoftwareRequest(apps: apps, data: data) }
                            .disabled(apps.isEmpty)
                            .buttonStyle(.borderedProminent)
                    }
                }
                .disabled(workspace.busy)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var actionTitle: String {
        if model.selected.count > 1, !apps.isEmpty { return "卸载 \(apps.count) 个应用…" }
        return data.isEmpty ? "卸载…" : "卸载与清理…"
    }

    private func status(count: Int) -> String {
        if model.rows.isEmpty { return model.scanning ? "正在读取应用…" : "" }
        let scope = model.source == .installed && model.filter != .all ? model.filter.rawValue + " · " : ""
        let reading = model.scanning ? " · 已核对 \(model.finished)/\(model.rows.count)" : ""
        return scope + "\(count) 个应用" + reading + (model.skipped > 0 ? " · \(model.skipped) 处无法读取" : "")
    }

    private func revealButton(_ url: URL) -> some View {
        Button("在访达中显示", systemImage: "folder") { reveal(url) }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("在访达中显示")
    }

    private func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func protected(_ url: URL) -> Bool {
        let path = url.path.precomposedStringWithCanonicalMapping.lowercased() + "/"
        return workspace.protectedPaths.contains { raw in
            let value = raw.precomposedStringWithCanonicalMapping.lowercased()
            let key = value.hasSuffix("/") ? value : value + "/"
            return key.hasPrefix(path) || path.hasPrefix(key)
        }
    }

    private func issue(_ app: SoftwareApp) -> String? {
        protected(app.url) ? "已加入保留列表" : app.removalIssue
    }
}

private func softwareSize(_ bytes: Int64, partial: Bool = false) -> String {
    if partial && bytes == 0 { return "无法读取" }
    return (partial ? "至少 " : "") + bytes.formatted(.byteCount(style: .file))
}

private struct SoftwareReview: View {
    let request: SoftwareRequest
    let perform: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.title).font(.title3.weight(.semibold))
            Text(request.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List {
                ForEach(request.apps) { item in row(item.url, bytes: item.allocatedBytes) }
                ForEach(request.data) { item in row(item.url, bytes: item.allocatedBytes) }
            }
            .listStyle(.inset)
            .frame(height: min(260, CGFloat(request.count) * 40 + 18))
            HStack {
                Text("\(request.count) 项 · \(softwareSize(request.allocated))").foregroundStyle(.secondary)
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("移到废纸篓", role: .destructive) {
                    dismiss()
                    perform()
                }
            }
        }
        .padding(22)
        .frame(width: 470)
    }

    private func row(_ url: URL, bytes: Int64?) -> some View {
        HStack {
            Text(url.path.shortPath).lineLimit(1).truncationMode(.middle).help(url.path)
            Spacer()
            if let bytes { Text(softwareSize(bytes)).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 5)
    }
}
