import AppKit
import CleanupKit
import SwiftUI

struct SoftwarePage: View {
    @Bindable var model: SoftwareModel
    @Environment(Workspace.self) private var workspace
    @State private var request: SoftwareRequest?
    @State private var hoveredSegment: String?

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
            HardwareSeam()
            if model.rows.isEmpty {
                empty
            } else {
                HStack(spacing: 14) {
                    inventory(visible)
                        .frame(width: 276)
                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .disabled(model.progress != nil)
            }
            HardwareSeam()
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

    // MARK: - Top Controls

    private var controls: some View {
        HStack(spacing: 10) {
            MechanicalSegmentedControl(
                options: SoftwareSource.allCases,
                selection: Binding(get: { model.source }, set: model.switchSource),
                label: \.rawValue
            )

            Spacer()

            HardwareSearchField(placeholder: "搜索名称或标识", text: $model.query)
                .frame(minWidth: 140, idealWidth: 196, maxWidth: 230)

            if model.source == .installed {
                Menu {
                    Picker("显示", selection: $model.filter) {
                        ForEach(SoftwareFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.inline)
                    Divider()
                    Picker("排序方式", selection: $model.order) {
                        ForEach(SoftwareOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.inline)
                } label: {
                    Image(systemName: model.filter == .all
                        ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(model.filter == .all ? TE.ink : TE.orange)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .frame(width: 30, height: 30)
                .background {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(red: 0.68, green: 0.675, blue: 0.662))
                            .offset(y: 1.8)
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(LinearGradient(colors: [TE.keycapTop, TE.keycapBottom], startPoint: .top, endPoint: .bottom))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(model.filter == .all ? Color.black.opacity(0.20) : TE.orange, lineWidth: 0.9))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(LinearGradient(colors: [Color.white.opacity(0.85), .clear], startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
                                    .padding(0.75)
                            )
                    }
                }
                .shadow(color: Color.black.opacity(0.13), radius: 2, y: 1.2)
                .help("\(model.filter.rawValue) · 按\(model.order.rawValue)排序")
            }

            if model.scanning {
                Button("停止扫描", systemImage: "stop.fill") { model.stopScan() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(HardwareIconKeyStyle(size: 30, dark: true))
                    .help("停止扫描")
            } else {
                Button("刷新", systemImage: "arrow.clockwise") { model.refresh() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(HardwareIconKeyStyle(size: 30))
                    .help("刷新应用和关联项目")
            }
        }
        .disabled(model.progress != nil)
        .padding(.horizontal, 20)
        .padding(.vertical, 11)
    }

    // MARK: - Empty States

    @ViewBuilder private var empty: some View {
        if model.scanning {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在读取应用…").font(.system(size: 13)).foregroundStyle(TE.inkSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.stopped {
            emptyState(symbol: "stop.circle", title: "已停止扫描", note: "尚未完成应用列表的读取。", actionTitle: "重新扫描") {
                model.refresh()
            }
        } else if let issue = model.readIssue {
            emptyState(symbol: "exclamationmark.triangle", title: "无法读取应用", note: issue, actionTitle: "重试") {
                model.refresh()
            }
        } else if model.source == .discarded {
            emptyState(symbol: "trash", title: "未找到已丢弃的应用", note: "仅检查当前用户废纸篓中的应用包。")
        } else {
            emptyState(symbol: "square.grid.2x2", title: "未找到应用", note: "")
        }
    }

    private func emptyState(symbol: String, title: String, note: String, actionTitle: String? = nil, action: (() -> Void)? = nil) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 28, weight: .light)).foregroundStyle(TE.inkMuted)
            Text(title).font(.system(size: 15, weight: .bold)).foregroundStyle(TE.ink)
            if !note.isEmpty {
                Text(note).font(.system(size: 12)).foregroundStyle(TE.inkSecondary)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Recessed Cartridge App Rack (Left Rail)

    private func inventory(_ visible: [SoftwareApp]) -> some View {
        let maxAppBytes = max(Int64(1), visible.compactMap(\.allocatedBytes).max() ?? 1)
        return Group {
            if visible.isEmpty {
                VStack(spacing: 10) {
                    Text("没有匹配的应用").font(.system(size: 12.5)).foregroundStyle(TE.inkSecondary)
                    if model.filter != .all && model.source == .installed {
                        Button("显示全部") { model.filter = .all; model.query = "" }
                            .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(visible) { item in
                            let sizeRatio = Double(max(0, item.allocatedBytes ?? 0)) / Double(maxAppBytes)
                            SoftwareCartridgeRow(
                                item: item,
                                subtitle: rowSubtitle(for: item),
                                sizeRatio: model.source == .installed ? sizeRatio : 0,
                                isSelected: model.selected.contains(item.url),
                                isProtected: item.restriction != nil || protected(item.url),
                                showIdleBadge: model.source == .installed && item.isUnused
                            ) {
                                let commandHeld = NSEvent.modifierFlags.contains(.command)
                                if commandHeld && model.source == .installed {
                                    var next = model.selected
                                    if next.contains(item.url) { next.remove(item.url) }
                                    else { next.insert(item.url) }
                                    model.select(next)
                                } else {
                                    model.select([item.url])
                                }
                            }
                            .contextMenu {
                                Button("在访达中显示", systemImage: "folder") { reveal(item.url) }
                                if model.source == .installed, !protected(item.url) {
                                    Button("加入保留列表", systemImage: "shield") {
                                        workspace.updateExclusions(workspace.protectedPaths + [item.url.path])
                                    }.disabled(workspace.busy)
                                }
                            }
                        }
                    }
                    .padding(7)
                }
                .scrollIndicators(.hidden)
            }
        }
        .background(TE.panelWell, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.black.opacity(0.14), lineWidth: 0.9))
    }

    private func rowSubtitle(for item: SoftwareApp) -> String {
        if model.source == .discarded { return item.version.isEmpty ? item.url.lastPathComponent : item.version }
        if model.order == .opened, item.allocatedBytes != nil {
            return item.lastOpened?.formatted(date: .abbreviated, time: .omitted) ?? "日期未知"
        }
        if let n = item.allocatedBytes { return softwareSize(n, partial: item.isPartial) }
        return model.scanning ? "正在计算…" : "待核对"
    }

    // MARK: - Right OLED App Module Inspector

    @ViewBuilder private var detail: some View {
        let selection = model.selection
        if selection.isEmpty {
            emptyState(
                symbol: "square.stack.3d.up",
                title: "选择左侧应用卡槽",
                note: model.source == .installed ? "检视应用本体与关联缓存占比，按住 ⌘ 可多选批量卸载。" : "逐个检查废纸篓应用的残留缓存与日志。"
            )
        } else if selection.count == 1, let item = selection.first {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    oledSummaryCard(item)
                    associations(item)
                }
                .padding(.bottom, 6)
            }
            .scrollIndicators(.hidden)
            .id(item.url)
        } else if model.source == .discarded {
            emptyState(symbol: "app", title: "请选择单个应用", note: "逐个检查各应用的残留项目。")
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text("已选 \(selection.count) 个应用").font(.system(size: 18, weight: .bold)).foregroundStyle(TE.ink)
                Text("批量卸载会保留所有关联数据，可在操作记录中逐项恢复。")
                    .font(.system(size: 12)).foregroundStyle(TE.inkSecondary)
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(selection) { item in
                            HardwareCard(padding: 10, radius: 9) {
                                HStack(spacing: 10) {
                                    SoftwareIcon(url: item.url, edge: 26)
                                    Text(item.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(TE.ink).lineLimit(1)
                                    Spacer()
                                    if let reason = issue(item) {
                                        SilkscreenBadge(text: reason, tint: TE.orange)
                                    } else if let n = item.allocatedBytes {
                                        Text(softwareSize(n)).font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    }
                                }
                            }
                            .help(item.url.path)
                        }
                    }
                }
            }
        }
    }

    private func oledSummaryCard(_ item: SoftwareApp) -> some View {
        let appBytes = max(0, item.allocatedBytes ?? 0)
        let selectableBytes = (model.relations?.items ?? [])
            .filter { $0.restriction == nil && !protected($0.url) }
            .reduce(Int64(0)) { $0 + ($1.allocatedBytes ?? 0) }
        let retainedBytes = (model.relations?.items ?? [])
            .filter { $0.restriction != nil || protected($0.url) }
            .reduce(Int64(0)) { $0 + ($1.allocatedBytes ?? 0) }
        let totalBytes = max(1, appBytes + selectableBytes + retainedBytes)

        return FlushOLEDWindow(padding: 18, radius: 13) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.white.opacity(0.14)))
                        SoftwareIcon(url: item.url, edge: 48)
                    }
                    .frame(width: 60, height: 60)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(item.name)
                                .font(.system(size: 20, weight: .bold, design: .monospaced))
                                .foregroundStyle(TE.oledInk)
                                .lineLimit(2)
                            if item.isRunning {
                                SilkscreenBadge(text: "ACTIVE", tint: TE.ledGreen, filled: true)
                            } else if model.source == .installed && item.isUnused {
                                SilkscreenBadge(text: "IDLE 180D+", tint: TE.ochre, filled: true)
                            }
                        }
                        HStack(spacing: 10) {
                            if !item.version.isEmpty { Text("v\(item.version)").lineLimit(1) }
                            if let n = item.allocatedBytes {
                                Text(softwareSize(n, partial: item.isPartial))
                                    .foregroundStyle(TE.orange)
                                    .fontWeight(.bold)
                            }
                            if let date = item.lastOpened {
                                Text("上次打开 \(date.formatted(date: .abbreviated, time: .omitted))")
                            }
                        }
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(TE.oledDim)
                        .monospacedDigit()

                        if let id = item.identifier {
                            Text(id)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(TE.oledMuted)
                                .lineLimit(1)
                                .textSelection(.enabled)
                        }
                    }

                    Spacer(minLength: 0)
                    Button("在访达中显示", systemImage: "folder") { reveal(item.url) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(HardwareIconKeyStyle(size: 30, dark: true))
                        .help("在访达中显示")
                }

                // Interactive 3-channel Field LCD bar
                if appBytes + selectableBytes + retainedBytes > 0 {
                    VStack(alignment: .leading, spacing: 8) {
                        LCDMeterBar(
                            segments: [
                                .init(id: "app", ratio: Double(appBytes) / Double(totalBytes), color: TE.orange),
                                .init(id: "cleanable", ratio: Double(selectableBytes) / Double(totalBytes), color: TE.blue),
                                .init(id: "retained", ratio: Double(retainedBytes) / Double(totalBytes), color: TE.ochre),
                            ],
                            cells: 36,
                            height: 7,
                            onDarkOLED: true,
                            highlightedID: hoveredSegment
                        )
                        HStack(spacing: 10) {
                            oledLegend(id: "app", title: "应用本体 \(softwareSize(appBytes))", color: TE.orange)
                            if selectableBytes > 0 {
                                oledLegend(id: "cleanable", title: "可清缓存 \(softwareSize(selectableBytes))", color: TE.blue)
                            }
                            if retainedBytes > 0 {
                                oledLegend(id: "retained", title: "受保护数据 \(softwareSize(retainedBytes))", color: TE.ochre)
                            }
                        }
                        .monospacedDigit()
                    }
                }

                Text(item.url.path.shortPath)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(TE.oledMuted)
                    .lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(item.url.path)

                if let reason = issue(item), item.source == .installed {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.fill").font(.system(size: 10.5))
                        Text(reason).font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(TE.ochre)
                }
            }
        }
    }

    private func oledLegend(id: String, title: String, color: Color) -> some View {
        let active = hoveredSegment == id
        return HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 7, height: 7)
            Text(title)
                .font(.system(size: 10.5, weight: active ? .bold : .medium, design: .monospaced))
                .foregroundStyle(active ? .white : TE.oledDim)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.white.opacity(active ? 0.14 : 0.04), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .onHover { inside in
            if inside { hoveredSegment = id }
            else if hoveredSegment == id { hoveredSegment = nil }
        }
    }

    @ViewBuilder private func associations(_ app: SoftwareApp) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(model.source == .installed ? "LINKED DATA · 关联项目" : "LEFTOVERS · 残留检查")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(TE.inkMuted)
                Spacer()
                if model.inspecting { ProgressView().controlSize(.small) }
            }

            if let message = model.inspectionIssue {
                Text(message).font(.system(size: 12)).foregroundStyle(TE.inkSecondary)
            } else if let linked = model.relations {
                if let note = linked.note, note != app.restriction || app.source == .discarded {
                    Text(note).font(.system(size: 12)).foregroundStyle(TE.inkSecondary)
                }
                if linked.items.isEmpty && linked.skipped == 0 {
                    HardwareCard(padding: 13, radius: 10, recessed: true) {
                        Text("未找到匹配的关联项目。")
                            .font(.system(size: 12))
                            .foregroundStyle(TE.inkSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    let selectable = linked.items.filter { $0.restriction == nil && !protected($0.url) }
                    let retained = linked.items.filter { $0.restriction != nil || protected($0.url) }

                    if !selectable.isEmpty {
                        HardwareCard(padding: 12, radius: 11, active: hoveredSegment == "cleanable") {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    RoundedRectangle(cornerRadius: 2).fill(TE.blue).frame(width: 7, height: 7)
                                    Text("可清理缓存与日志")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(TE.ink)
                                }
                                .padding(.bottom, 2)
                                ForEach(selectable) { row in
                                    let on = model.checked.contains(row.url)
                                    HStack(spacing: 10) {
                                        Button {
                                            if on { model.checked.remove(row.url) }
                                            else { model.checked.insert(row.url) }
                                        } label: {
                                            HStack(spacing: 10) {
                                                HardwareCheckbox(mark: on ? .checked : .unchecked)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(row.kind.rawValue).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(TE.ink)
                                                    Text(row.url.path.shortPath)
                                                        .font(.system(size: 10.5, design: .monospaced))
                                                        .foregroundStyle(TE.inkMuted)
                                                        .lineLimit(1).truncationMode(.middle)
                                                }
                                                Spacer()
                                                if let size = row.allocatedBytes {
                                                    Text(softwareSize(size)).font(.system(size: 12, weight: .semibold, design: .monospaced)).monospacedDigit()
                                                }
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        revealButton(row.url)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(TE.panelWell.opacity(on ? 0.65 : 0.35), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    .help(row.url.path)
                                }
                            }
                        }
                    }

                    if !retained.isEmpty {
                        HardwareCard(padding: 12, radius: 11, recessed: true, active: hoveredSegment == "retained") {
                            DisclosureGroup {
                                retainedRows(retained)
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: "lock.fill").font(.system(size: 10.5)).foregroundStyle(TE.ochre)
                                    Text("受保护位置 · 仅定位保留（\(retained.count) 项）")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(TE.inkSecondary)
                                }
                            }
                        }
                    }
                }
                if linked.skipped > 0 {
                    Text("有 \(linked.skipped) 处无法读取。").font(.system(size: 11.5)).foregroundStyle(TE.orange)
                }
                if let extra = model.extra {
                    if !extra.items.isEmpty {
                        HardwareCard(padding: 12, radius: 11, recessed: true) {
                            DisclosureGroup("容器与系统服务 · 保留 \(extra.items.count) 项") {
                                retainedRows(extra.items)
                            }
                            .font(.system(size: 12, weight: .semibold))
                        }
                    } else if extra.skipped == 0 {
                        Text("未发现更多容器或系统服务位置。").font(.system(size: 11.5)).foregroundStyle(TE.inkMuted)
                    }
                    if extra.skipped > 0 {
                        Text("另有 \(extra.skipped) 处无法读取。").font(.system(size: 11.5)).foregroundStyle(TE.orange)
                    }
                } else if model.checkingExtra {
                    ProgressView().controlSize(.small)
                } else if app.identifier != nil {
                    Button("检查容器和系统服务") { model.checkAdditionalLocations(app) }
                        .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                        .help("仅核对位置，保留其中的数据")
                }
            }
        }
    }

    private func retainedRows(_ rows: [SoftwareData]) -> some View {
        VStack(spacing: 6) {
            ForEach(rows) { row in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.kind.rawValue).font(.system(size: 12, weight: .semibold)).foregroundStyle(TE.ink)
                        Text(row.url.path.shortPath)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(TE.inkMuted)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    SilkscreenBadge(text: row.restriction ?? "已保护", tint: TE.inkSecondary)
                    revealButton(row.url)
                }
                .help(row.url.path)
                .padding(.top, 5)
            }
        }
    }

    // MARK: - Bottom Hardware Action Strip

    private func actions(count: Int) -> some View {
        HStack(spacing: 12) {
            if let progress = model.progress {
                ProgressView().controlSize(.small)
                Text(progress).font(.system(size: 12, weight: .semibold, design: .monospaced)).monospacedDigit()
                Spacer()
                Button("停止") { model.stopOperation() }
                    .buttonStyle(TactileKeyButtonStyle(tone: .charcoal, compact: true))
            } else {
                if model.scanning { ProgressView().controlSize(.small) }
                Text(status(count: count))
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .foregroundStyle(TE.inkSecondary)
                    .monospacedDigit()
                if model.canResume {
                    Button("继续扫描") { model.resume() }
                        .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                }
                Spacer(minLength: 0)
                Group {
                    if !data.isEmpty {
                        Button(model.source == .discarded ? "清理残留…" : "仅清数据…") {
                            request = SoftwareRequest(apps: [], data: data)
                        }
                        .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                    }
                    if model.source == .installed {
                        Button(actionTitle) { request = SoftwareRequest(apps: apps, data: data) }
                            .buttonStyle(TactileKeyButtonStyle(tone: .orange, compact: true))
                            .disabled(apps.isEmpty)
                    }
                }
                .disabled(workspace.busy)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(TE.chassisBottom)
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
            .buttonStyle(HardwareIconKeyStyle(size: 26))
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

private struct SoftwareCartridgeRow: View {
    let item: SoftwareApp
    let subtitle: String
    let sizeRatio: Double
    let isSelected: Bool
    let isProtected: Bool
    let showIdleBadge: Bool
    let onTap: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                SoftwareIcon(url: item.url, edge: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(isSelected ? .white : TE.ink)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(isSelected ? TE.orange : TE.inkSecondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if item.isRunning {
                    HardwareLED(isOn: true, color: TE.ledGreen, size: 5.5)
                        .help("运行中")
                } else if showIdleBadge {
                    SilkscreenBadge(text: "闲置", tint: TE.ochre)
                } else if isProtected {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.6) : TE.inkMuted)
                        .help(item.restriction ?? "已保护")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 46)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                            ? LinearGradient(colors: [TE.keycapDarkTop, TE.keycapDarkBottom], startPoint: .top, endPoint: .bottom)
                            : LinearGradient(colors: [hovered ? Color(white: 0.985) : TE.keycapTop, TE.keycapBottom], startPoint: .top, endPoint: .bottom)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? Color.black.opacity(0.5) : Color.black.opacity(hovered ? 0.22 : 0.12), lineWidth: 0.85)
            )
            .overlay(alignment: .bottomLeading) {
                if sizeRatio > 0.04 {
                    GeometryReader { proxy in
                        Rectangle()
                            .fill(isSelected ? TE.orange : TE.orange.opacity(0.55))
                            .frame(width: max(6, proxy.size.width * min(1, sizeRatio)), height: 2)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .allowsHitTesting(false)
                }
            }
            .shadow(color: Color.black.opacity(0.08), radius: 1.5, y: 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(item.url.path)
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
            HStack {
                Text(request.title).font(.system(size: 16, weight: .bold)).foregroundStyle(TE.ink)
                Spacer()
                MachinedScrew(diameter: 10)
            }
            Text(request.detail)
                .font(.system(size: 12))
                .foregroundStyle(TE.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            FlushOLEDWindow(padding: 10, radius: 10) {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(request.apps) { item in row(item.url, bytes: item.allocatedBytes) }
                        ForEach(request.data) { item in row(item.url, bytes: item.allocatedBytes) }
                    }
                }
            }
            .frame(height: min(260, CGFloat(request.count) * 40 + 24))

            HStack {
                Text("\(request.count) 项 · \(softwareSize(request.allocated))")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(TE.inkSecondary)
                    .monospacedDigit()
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                    .keyboardShortcut(.cancelAction)
                Button("移到废纸篓") {
                    dismiss()
                    perform()
                }
                .buttonStyle(TactileKeyButtonStyle(tone: .danger, compact: true))
            }
        }
        .padding(20)
        .frame(width: 490)
        .background(AnodizedChassisBackground())
        .preferredColorScheme(.light)
    }

    private func row(_ url: URL, bytes: Int64?) -> some View {
        HStack {
            Text(url.path.shortPath)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(TE.oledInk)
                .lineLimit(1).truncationMode(.middle)
                .help(url.path)
            Spacer()
            if let bytes {
                Text(softwareSize(bytes))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(TE.orange)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
