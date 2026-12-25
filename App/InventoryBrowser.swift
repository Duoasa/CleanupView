import AppKit
import CleanupKit
import SwiftUI

struct InventoryBrowser: View {
    @Bindable var model: ReviewModel
    @Environment(Workspace.self) private var workspace
    @State private var inspected: IndexedItem?
    @State private var pin: URL?

    private var heading: String {
        if model.reviewing { return "检查所选项" }
        if model.wholeMac && model.trail.count == 1 { return "整个 Mac" }
        return model.query.category?.groupName ?? model.trail.last?.name.analysisName ?? "文件夹"
    }

    var body: some View {
        VStack(spacing: 0) {
            navigation
            if !model.smart && !model.reviewing { analysisFilters }
            HardwareSeam()
            if model.rows.items.isEmpty {
                if model.loading {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(TE.inkMuted)
                        Text(model.reviewing && model.total.count == 0 ? "尚未选择文件" : "没有匹配的项目")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(TE.inkSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if model.showMap && model.hasMap {
                AllocationMap(model: model) { inspected = $0 }.disabled(!model.canEdit)
            } else {
                entries
            }
            if !(model.showMap && model.hasMap) && (model.rows.hasNext || model.query.page > 0) {
                HardwareSeam()
                pagination
            }
        }
        .sheet(item: $inspected) { item in ItemInfo(item: item) }
        .alert("加入保留列表？", isPresented: Binding(get: { pin != nil }, set: { if !$0 { pin = nil } }),
               presenting: pin) { url in
            Button("取消", role: .cancel) {}
            Button("加入") { workspace.updateExclusions(workspace.protectedPaths + [url.path]) }
        } message: { url in
            Text("将保留“\(url.lastPathComponent)”。当前扫描结果会关闭。")
        }
    }

    private var navigation: some View {
        HStack(spacing: 10) {
            if model.smart {
                Button {
                    model.back()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 10.5, weight: .bold))
                        Text(model.backTitle)
                    }
                }
                .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                .keyboardShortcut("[")
            } else if model.reviewing || model.trail.count > 1 {
                Button("返回", systemImage: "chevron.left") { model.back() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(HardwareIconKeyStyle(size: 30))
                    .help("返回")
                    .keyboardShortcut("[")
            }

            if !model.smart && !model.reviewing {
                Menu {
                    ForEach(Array(model.trail.enumerated().reversed()), id: \.element.id) { index, item in
                        Button(index == 0 && model.wholeMac ? "整个 Mac" : item.url.path.shortPath) {
                            model.back(to: index + 1)
                        }.disabled(index == model.trail.count - 1)
                    }
                    if !model.wholeMac {
                        Divider()
                        Button("分析整个 Mac") { workspace.analyzeMac() }.disabled(workspace.busy)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: model.wholeMac && model.trail.count == 1 ? "internaldrive" : "folder.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(TE.orange)
                        Text(heading)
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(TE.ink)
                            .lineLimit(1).truncationMode(.head)
                        if model.trail.count > 1 || !model.wholeMac {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(TE.inkMuted)
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(maxWidth: 320, alignment: .leading)
                .help(model.trail.last?.url.path ?? "")
            } else {
                Text(heading)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(TE.ink)
            }

            Spacer(minLength: 4)

            if model.smart && !model.reviewing {
                MechanicalSegmentedControl(
                    options: InventoryQuery.Filter.allCases,
                    selection: queryValue(\.filter),
                    label: \.rawValue
                )
            }

            if model.hasMap {
                Button(model.showMap ? "列表" : "空间图",
                       systemImage: model.showMap ? "list.bullet" : "rectangle.split.2x2") {
                    model.showMap.toggle()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(HardwareIconKeyStyle(size: 30))
                .help(model.showMap ? "切换到列表" : "切换到空间图")
            }

            HardwareSearchField(
                placeholder: "搜索文件名",
                text: Binding(
                    get: { model.query.search },
                    set: { text in model.change({ $0.search = text }, debounce: true) }
                ),
                onClear: { model.change { $0.search = "" } }
            )
            .frame(minWidth: 120, idealWidth: 174, maxWidth: 200)

            Menu {
                Picker("排序方式", selection: queryValue(\.sort)) {
                    ForEach(InventoryQuery.Ordering.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.inline)
                if !(model.hasMap && model.showMap) {
                    Divider()
                    Button("选择本页可选文件") { model.select(model.rows.items.filter(\.selectable).map(\.id), true) }
                        .disabled(!model.canEdit || model.reviewing)
                    Button("取消本页选择") { model.select(model.rows.items.map(\.id), false) }.disabled(!model.canEdit)
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(TE.ink)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(TE.keycapTop))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.black.opacity(0.18), lineWidth: 0.8))
            .help("排序与本页选择")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 11)
    }

    private func queryValue<T>(_ key: WritableKeyPath<InventoryQuery, T>) -> Binding<T> {
        Binding(get: { model.query[keyPath: key] },
                set: { new in model.change { $0[keyPath: key] = new } })
    }

    private var analysisFilters: some View {
        HStack(spacing: 12) {
            MechanicalSegmentedControl(
                options: [InventoryQuery.Mode.folder, .largest, .old, .files],
                selection: queryValue(\.mode)
            ) { mode in
                if mode == .folder && model.wholeMac { return "当前目录" }
                if mode == .largest && model.wholeMac { return "最大文件" }
                return mode.rawValue
            }

            Spacer()

            switch model.query.mode {
            case .largest:
                Menu {
                    Picker("最小占用", selection: queryValue(\.minimumBytes)) {
                        ForEach([Int64(10_000_000), 50_000_000, 100_000_000, 500_000_000, 1_000_000_000], id: \.self) { bytes in
                            Text("≥ \(diskSize(bytes))").tag(bytes)
                        }
                    }.pickerStyle(.inline)
                } label: {
                    HStack(spacing: 5) {
                        Text("门槛 ≥ \(diskSize(model.query.minimumBytes))")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9))
                    }
                    .foregroundStyle(TE.ink)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .padding(.horizontal, 10).frame(height: 28)
                .background(TE.keycapTop, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.black.opacity(0.16), lineWidth: 0.8))

            case .old:
                Menu {
                    Picker("未访问或修改", selection: queryValue(\.days)) {
                        ForEach([30, 90, 180, 365, 730], id: \.self) { days in
                            Text("\(days) 天以上").tag(days)
                        }
                    }.pickerStyle(.inline)
                } label: {
                    HStack(spacing: 5) {
                        Text("\(model.query.days) 天未访问或修改")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9))
                    }
                    .foregroundStyle(TE.ink)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .padding(.horizontal, 10).frame(height: 28)
                .background(TE.keycapTop, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.black.opacity(0.16), lineWidth: 0.8))
                .help("按最后访问及修改时间筛选，两者都早于所选天数。")

            default:
                if let folder = model.trail.last {
                    Text("\(folder.count.formatted()) 个文件 · \(folder.partial ? "至少 " : "")\(diskSize(folder.allocated))")
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(TE.inkSecondary)
                        .lineLimit(1)
                        .monospacedDigit()
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 11)
    }

    private var pagination: some View {
        HStack(spacing: 10) {
            Spacer()
            Button("上一页", systemImage: "chevron.left") { turn(-1) }
                .labelStyle(.iconOnly)
                .buttonStyle(HardwareIconKeyStyle(size: 28))
                .disabled(model.query.page == 0)
            Text("第 \(model.query.page + 1) 页")
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(TE.inkSecondary)
                .monospacedDigit()
            Button("下一页", systemImage: "chevron.right") { turn(1) }
                .labelStyle(.iconOnly)
                .buttonStyle(HardwareIconKeyStyle(size: 28))
                .disabled(!model.rows.hasNext)
        }
        .disabled(!model.canEdit)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    private func turn(_ delta: Int) {
        model.query.page += delta
        model.reload()
    }

    private var entries: some View {
        let items = model.rows.items
        let browsing = model.query.mode == .folder && model.query.search.isEmpty
        let style: FileRow.Style = model.reviewing ? .review : model.smart ? .smart :
            browsing ? .folder : model.query.mode == .old ? .old : .path
        let rootBytes = !model.smart && !model.reviewing ? model.trail.last?.allocated : nil
        let changes = browsing && model.trail.count == 1 ? model.changes?.byName : nil
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(items.indices, id: \.self) { index in
                        let item = items[index]
                        FileRow(item: item, style: style, rootBytes: rootBytes, delta: changes?[item.name],
                                model: model, inspected: $inspected, pin: $pin)
                            .equatable()
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .allowsHitTesting(model.canEdit)
            .onChange(of: items.first?.id) {
                if let id = model.returnTarget, let index = items.firstIndex(where: { $0.id == id }) {
                    reader.scrollTo(index, anchor: .center)
                } else {
                    reader.scrollTo(0, anchor: .top)
                }
            }
        }
    }
}

private struct FileRow: View, Equatable {
    enum Style { case folder, path, old, smart, review }
    let item: IndexedItem
    let style: Style
    let rootBytes: Int64?
    let delta: Int64?
    let model: ReviewModel
    @Binding var inspected: IndexedItem?
    @Binding var pin: URL?
    @Environment(Workspace.self) private var workspace
    @State private var hovered = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.style == rhs.style && lhs.rootBytes == rhs.rootBytes &&
            lhs.delta == rhs.delta && lhs.model === rhs.model
    }

    var body: some View {
        HStack(spacing: 12) {
            if item.selectable {
                Button {
                    model.select([item.id], !item.picked)
                } label: {
                    HardwareCheckbox(mark: item.picked ? .checked : .unchecked)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel((item.picked ? "取消选择" : "选择") + item.name)
            } else if item.canBrowse {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(TE.blue.opacity(0.14))
                    Image(systemName: "folder.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(TE.blue)
                }
                .frame(width: 24, height: 24)
            } else {
                Image(systemName: "lock.fill")
                    .font(.system(size: 11))
                    .frame(width: 24)
                    .foregroundStyle(TE.inkMuted)
                    .help(item.explanation)
            }

            Button {
                guard model.canEdit else { return }
                if item.canBrowse { model.openFolder(item) }
                else { inspected = item }
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 7) {
                            Text(item.name.analysisName)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(item.selectable || item.canBrowse ? TE.ink : TE.inkSecondary)
                                .lineLimit(1).truncationMode(.middle)
                            if style == .smart && !item.explanation.isEmpty {
                                SilkscreenBadge(text: item.explanation, tint: TE.inkSecondary)
                            }
                        }
                        Text(subtitle(item))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(TE.inkSecondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    if let delta {
                        SilkscreenBadge(
                            text: (delta > 0 ? "+" : "−") + diskSize(abs(delta)),
                            tint: delta > 0 ? TE.orange : TE.sage
                        )
                        .help("相比上次扫描")
                    }
                    if let rootBytes {
                        let fraction = min(1, Double(item.allocated) / Double(max(1, rootBytes)))
                        RoundedRectangle(cornerRadius: 2).fill(Color.black.opacity(0.10)).frame(width: 78, height: 5)
                            .overlay(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 2).fill(TE.orange)
                                    .frame(width: max(3, 78 * fraction))
                            }
                            .accessibilityLabel("占当前目录比例")
                            .accessibilityValue(fraction.formatted(.percent))
                    }
                    Text(item.sizeLabel)
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(TE.ink)
                        .monospacedDigit()
                        .frame(minWidth: 82, alignment: .trailing)
                    if item.canBrowse {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(hovered ? TE.orange : TE.inkMuted)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(item.url.path)

            Button("在访达中显示", systemImage: "magnifyingglass") { reveal(item.url) }
                .labelStyle(.iconOnly)
                .buttonStyle(HardwareIconKeyStyle(size: 26))
                .help("在访达中显示")
        }
        .padding(.horizontal, 13)
        .frame(height: 50)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(LinearGradient(
                    colors: [hovered ? Color(white: 0.99) : TE.keycapTop, TE.keycapBottom],
                    startPoint: .top, endPoint: .bottom
                ))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(item.picked ? TE.orange : Color.black.opacity(hovered ? 0.22 : 0.12),
                              lineWidth: item.picked ? 1.25 : 0.85)
        )
        .shadow(color: Color.black.opacity(0.07), radius: 2, y: 1)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .contextMenu {
            if item.canBrowse { Button("打开文件夹") { model.openFolder(item) } }
            Button("在访达中显示") { reveal(item.url) }
            Button("复制路径") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.url.path, forType: .string)
            }
            Button("显示简介") { inspected = item }
            Divider()
            Button("加入保留列表…") { pin = item.url }.disabled(workspace.busy)
        }
    }

    private func subtitle(_ item: IndexedItem) -> String {
        if item.isFolder {
            if !item.canBrowse { return item.explanation }
            let suffix = item.folderNote.map { " · " + $0 } ?? ""
            return "\(item.count.formatted()) 个文件" + suffix
        }
        if style == .folder {
            let date = item.modified.formatted(date: .abbreviated, time: .omitted)
            return item.selectable ? date : item.explanation + " · " + date
        }
        let parent = item.url.deletingLastPathComponent().path.shortPath
        if style == .review || style == .smart { return parent }
        if style == .old {
            return "上次访问 \(item.accessed.formatted(date: .numeric, time: .omitted)) · \(parent)"
        }
        return parent
    }
}

private func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

private struct ItemInfo: View {
    let item: IndexedItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(item.name.analysisName).font(.system(size: 16, weight: .bold)).foregroundStyle(TE.ink).lineLimit(2)
                Spacer()
                MachinedScrew(diameter: 10)
            }

            FlushOLEDWindow(padding: 14, radius: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.url.path)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .foregroundStyle(TE.oledDim)
                        .lineLimit(4)
                    Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1)
                    infoRow("占用空间", value: item.sizeLabel, accent: TE.orange)
                    if !item.isFolder || item.canBrowse {
                        infoRow("逻辑大小", value: (item.partial ? "≥ " : "") + diskSize(item.logical))
                    }
                    infoRow("上次修改", value: item.modified.formatted())
                    infoRow("上次访问", value: item.accessed.formatted())
                }
            }

            if let note = item.folderNote {
                Text(note).font(.system(size: 12)).foregroundStyle(TE.inkSecondary)
            }
            if !item.explanation.isEmpty {
                Text(item.explanation).font(.system(size: 12)).foregroundStyle(TE.inkSecondary)
            }

            HStack {
                Button("在访达中显示") { reveal(item.url) }
                    .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(TactileKeyButtonStyle(tone: .orange, compact: true))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 470)
        .background(AnodizedChassisBackground())
        .preferredColorScheme(.light)
    }

    private func infoRow(_ title: String, value: String, accent: Color = TE.oledInk) -> some View {
        HStack {
            Text(title).font(.system(size: 11.5)).foregroundStyle(TE.oledDim)
            Spacer()
            Text(value).font(.system(size: 11.5, weight: .semibold, design: .monospaced)).foregroundStyle(accent).monospacedDigit()
        }
    }
}

struct ScanInfo: View {
    let model: ReviewModel
    @Environment(\.dismiss) private var dismiss

    private func time(_ elapsed: Duration) -> String {
        let seconds = elapsed / Duration.seconds(1)
        if seconds < 0.1 { return "\(max(1, Int((seconds * 1000).rounded()))) 毫秒" }
        return seconds.formatted(.number.precision(.fractionLength(2))) + " 秒"
    }

    private var indexSummary: [(title: String, value: String)] {
        guard model.wholeMac, let pulse = model.pulse else { return [] }
        var mode = pulse.incremental == true ? "目录增量扫描" : "完整扫描"
        if let count = pulse.refreshed {
            mode += pulse.incremental == true ? " · 重读 \(count.formatted()) 个目录" : " · 读取 \(count.formatted()) 个目录"
        }
        var entries = [("扫描方式", mode)]
        if let total = model.scanElapsed {
            let space = model.spaceElapsed.map { "空间就绪 " + time($0) + " · " } ?? ""
            entries.append(("耗时", space + "总计 " + time(total)))
        }
        if let saved = pulse.persisted {
            entries.append(("本机索引", saved ? "已保存" : "本次未保存"))
        }
        return entries
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let pulse = model.pulse {
                HStack(spacing: 8) {
                    HardwareLED(isOn: true, color: pulse.partial ? TE.orange : TE.ledGreen, size: 7)
                    Text(pulse.partial ? "扫描结果不完整" : "扫描详情")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(TE.ink)
                    if pulse.partial {
                        SilkscreenBadge(text: "PARTIAL", tint: TE.orange, filled: true)
                    }
                    Spacer()
                    MachinedScrew(diameter: 10)
                }

                FlushOLEDWindow(padding: 14, radius: 11) {
                    VStack(spacing: 7) {
                        ForEach(indexSummary, id: \.title) { item in
                            detailRow(item.title, value: item.value)
                        }
                        detailRow(model.wholeMac ? "统计文件" : "扫描到的文件", value: pulse.totals.files.formatted())
                        detailRow("文件夹", value: pulse.directories.formatted())
                        detailRow("占用空间", value: diskSize(pulse.totals.allocated), highlight: TE.orange)
                        detailRow("逻辑大小", value: diskSize(pulse.totals.logical))
                        if let change = model.changes {
                            detailRow(
                                "相比上次扫描（" + change.since.formatted(date: .omitted, time: .standard) + "）",
                                value: (change.total > 0 ? "+" : change.total < 0 ? "−" : "") + diskSize(abs(change.total))
                            )
                        }
                        Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1).padding(.vertical, 2)
                        detailRow("重复引用", value: pulse.duplicates.formatted())
                        detailRow("已跳过符号链接", value: pulse.links.formatted())
                        detailRow("未下载的云端项目", value: pulse.placeholders.formatted())
                        detailRow("其他挂载点", value: pulse.mounts.formatted())
                        if model.wholeMac {
                            detailRow("跳过的系统别名和挂载目录", value: pulse.omitted.formatted())
                        }
                        detailRow(
                            pulse.failures > model.issues.count ? "读取失败（显示前 \(model.issues.count) 项）" : "读取失败",
                            value: pulse.failures.formatted(),
                            highlight: pulse.failures > 0 ? TE.orange : nil
                        )
                    }
                }

                if !model.issues.isEmpty {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(model.issues) { issue in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(issue.path.shortPath)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(TE.ink)
                                        .lineLimit(1).truncationMode(.middle)
                                    Text(issue.reason)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(TE.inkSecondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(TE.keycapTop, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .help(issue.path)
                            }
                        }
                    }
                    .frame(minHeight: 70, maxHeight: 114)
                }

                Group {
                    if model.wholeMac {
                        Text("已用空间含快照和不可读内容。文件按分配块相加，共享块可能重复计入。≥ 表示仅统计可读部分。")
                        if model.issues.contains(where: { $0.code == EACCES || $0.code == EPERM }) {
                            Text("可在「系统设置 › 隐私与安全性」中检查文件访问权限，之后重新扫描。")
                        }
                    } else {
                        Text("按磁盘分配块统计。共享块、快照和废纸篓可能影响实际可用空间。")
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(TE.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Button("复制统计") {
                        let lines = ["# CleanupView · " + model.title]
                            + indexSummary.map { $0.title + " " + $0.value }
                            + ["文件数 \(pulse.totals.files)", "占用 \(pulse.totals.allocated) B",
                               "逻辑大小 \(pulse.totals.logical) B", "读取失败 \(pulse.failures)",
                               "未下载 \(pulse.placeholders)", "跳过挂载点 \(pulse.mounts)"]
                            + pulse.groups.keys.sorted().map { "- \($0.groupName) \(pulse.groups[$0]?.allocated ?? 0) B" }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
                    }
                    .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                    .help("只复制分类统计，不含具体路径")
                    Spacer()
                    Button("完成") { dismiss() }
                        .buttonStyle(TactileKeyButtonStyle(tone: .orange, compact: true))
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 500)
        .background(AnodizedChassisBackground())
        .preferredColorScheme(.light)
    }

    private func detailRow(_ title: String, value: String, highlight: Color? = nil) -> some View {
        HStack {
            Text(title).font(.system(size: 11.5)).foregroundStyle(TE.oledDim)
            Spacer()
            Text(value)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(highlight ?? TE.oledInk)
                .monospacedDigit()
        }
    }
}
