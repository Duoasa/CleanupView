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
            Divider()
            if model.rows.items.isEmpty {
                if model.loading {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView(model.reviewing && model.total.count == 0 ? "尚未选择文件" : "没有匹配的项目",
                        systemImage: "doc.text.magnifyingglass")
                }
            } else if model.showMap && model.hasMap {
                AllocationMap(model: model) { inspected = $0 }.disabled(!model.canEdit)
            } else {
                entries
            }
            if !(model.showMap && model.hasMap) && (model.rows.hasNext || model.query.page > 0) {
                Divider()
                pagination
            }
        }
        .sheet(item: $inspected) { item in ItemInfo(item: item) }
        .alert("加入保留列表？", isPresented: Binding(get: { pin != nil }, set: { if !$0 { pin = nil } }),
               presenting: pin) { url in
            Button("取消",role: .cancel) {}
            Button("加入") { workspace.updateExclusions(workspace.protectedPaths + [url.path]) }
        } message: { url in
            Text("将保留“\(url.lastPathComponent)”。当前扫描结果会关闭。")
        }
    }

    private var navigation: some View {
        HStack(spacing: 9) {
            if model.smart {
                Button(model.backTitle, systemImage: "chevron.left") { model.back() }
                    .keyboardShortcut("[")
            } else if model.reviewing || model.trail.count > 1 {
                Button("返回", systemImage: "chevron.left") { model.back() }
                    .labelStyle(.iconOnly).help("返回").keyboardShortcut("[")
            }
            if !model.smart && !model.reviewing {
                Menu {
                    ForEach(Array(model.trail.enumerated().reversed()),id: \.element.id) { index, item in
                        Button(index == 0 && model.wholeMac ? "整个 Mac" : item.url.path.shortPath) {
                            model.back(to: index + 1)
                        }.disabled(index == model.trail.count - 1)
                    }
                    if !model.wholeMac {
                        Divider()
                        Button("分析整个 Mac") { workspace.analyzeMac() }.disabled(workspace.busy)
                    }
                } label: {
                    Label(heading, systemImage: model.wholeMac && model.trail.count == 1 ? "internaldrive" : "folder")
                        .lineLimit(1).truncationMode(.head)
                }.menuStyle(.borderlessButton).frame(maxWidth: 320, alignment: .leading)
                    .help(model.trail.last?.url.path ?? "")
            } else {
                Text(heading).font(.headline)
            }
            Spacer(minLength: 4)
            if model.smart && !model.reviewing {
                Picker("筛选",selection: queryValue(\.filter)) {
                    ForEach(InventoryQuery.Filter.allCases,id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().fixedSize()
            }
            if model.hasMap {
                Button(model.showMap ? "列表" : "空间图",
                       systemImage: model.showMap ? "list.bullet" : "rectangle.split.2x2") {
                    model.showMap.toggle()
                }.labelStyle(.iconOnly).help(model.showMap ? "列表" : "空间图")
            }
            HStack(spacing: 3) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索文件名", text: Binding(get: { model.query.search }, set: { text in
                    model.change({ $0.search = text }, debounce: true)
                })).textFieldStyle(.plain)
                if !model.query.search.isEmpty {
                    Button("清除",systemImage: "xmark.circle.fill") { model.change { $0.search = "" } }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal,7).padding(.vertical,5)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
            .frame(minWidth: 108, idealWidth: 160, maxWidth: 185)
            Menu("排序与选择",systemImage: "arrow.up.arrow.down") {
                Picker("排序方式", selection: queryValue(\.sort)) {
                    ForEach(InventoryQuery.Ordering.allCases,id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.inline)
                if !(model.hasMap && model.showMap) {
                    Divider()
                    Button("选择本页可选文件") { model.select(model.rows.items.filter(\.selectable).map(\.id),true) }
                        .disabled(!model.canEdit || model.reviewing)
                    Button("取消本页选择") { model.select(model.rows.items.map(\.id),false) }.disabled(!model.canEdit)
                }
            }.labelStyle(.iconOnly).fixedSize()
        }
        .padding(.horizontal,18).padding(.vertical,12)
    }

    private func queryValue<T>(_ key: WritableKeyPath<InventoryQuery,T>) -> Binding<T> {
        Binding(get: { model.query[keyPath: key] },
                set: { new in model.change { $0[keyPath: key] = new } })
    }

    private var analysisFilters: some View {
        HStack {
            Picker("范围",selection: queryValue(\.mode)) {
                ForEach([InventoryQuery.Mode.folder,.largest,.old,.files], id: \.self) { mode in
                    Text(mode == .folder && model.wholeMac ? "当前目录" :
                            mode == .largest && model.wholeMac ? "最大文件" : mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            Spacer()
            switch model.query.mode {
            case .largest:
                Picker("最小占用", selection: queryValue(\.minimumBytes)) {
                    ForEach([Int64(10_000_000),50_000_000,100_000_000,500_000_000,1_000_000_000],id: \.self) { bytes in
                        Text("≥ \(diskSize(bytes))").tag(bytes)
                    }
                }.fixedSize().labelsHidden()
            case .old:
                Picker("未访问或修改", selection: queryValue(\.days)) {
                    ForEach([30,90,180,365,730],id: \.self) { days in
                        Text("\(days) 天以上").tag(days)
                    }
                }.fixedSize().labelsHidden().help("按最后访问及修改时间筛选，两者都早于所选天数。")
            default:
                if let folder = model.trail.last {
                    Text("\(folder.count) 个文件 · \(folder.partial ? "至少 " : "")\(diskSize(folder.allocated))")
                        .foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
                }
            }
        }.padding(.horizontal,18).padding(.bottom,12)
    }

    private var pagination: some View {
        HStack {
            Spacer()
            Button("上一页", systemImage: "chevron.left") { turn(-1) }.disabled(model.query.page == 0)
            Text("第 \(model.query.page + 1) 页").monospacedDigit()
            Button("下一页", systemImage: "chevron.right") { turn(1) }.disabled(!model.rows.hasNext)
        }.labelStyle(.iconOnly).disabled(!model.canEdit).padding(.horizontal,18).padding(.vertical,8)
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
                LazyVStack(spacing: 0) {
                    // Reuse visible slots across pages. Actions always carry the immutable item id.
                    ForEach(items.indices, id: \.self) { index in
                        let item = items[index]
                        FileRow(item: item, style: style, rootBytes: rootBytes, delta: changes?[item.name],
                                model: model, inspected: $inspected, pin: $pin)
                            .equatable()
                    }
                }
            }
            .background(.background)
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

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.style == rhs.style && lhs.rootBytes == rhs.rootBytes &&
            lhs.delta == rhs.delta && lhs.model === rhs.model
    }

    var body: some View {
        HStack(spacing: 10) {
            if item.selectable {
                Toggle("选择\(item.name)",isOn: Binding(get: { item.picked }, set: { model.select([item.id], $0) }))
                    .toggleStyle(.checkbox).labelsHidden()
            } else if item.canBrowse {
                Image(systemName: "folder.fill").foregroundStyle(Color.accentColor).font(.title3)
                    .frame(width: 16)
            } else {
                Image(systemName: "lock").frame(width: 16).foregroundStyle(.secondary).help(item.explanation)
            }
            Button {
                guard model.canEdit else { return }
                if item.canBrowse { model.openFolder(item) }
                else { inspected = item }
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading,spacing: 3) {
                        Text(item.name.analysisName).lineLimit(1).truncationMode(.middle)
                        Text(subtitle(item)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    if let delta {
                        Text((delta > 0 ? "+" : "−") + diskSize(abs(delta)))
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit().help("相比上次扫描")
                    }
                    if let rootBytes {
                        let fraction = min(1,Double(item.allocated) / Double(max(1,rootBytes)))
                        Capsule().fill(.quaternary).frame(width: 88, height: 5)
                            .overlay(alignment: .leading) {
                                Capsule().fill(Color.accentColor).frame(width: 88 * fraction)
                            }
                            .accessibilityLabel("占当前目录比例")
                            .accessibilityValue(fraction.formatted(.percent))
                    }
                    Text(item.sizeLabel)
                        .monospacedDigit().frame(minWidth: 88, alignment: .trailing)
                    if item.canBrowse { Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(item.url.path)
            Button("在访达中显示",systemImage: "magnifyingglass") { reveal(item.url) }
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                .help("在访达中显示")
        }
        .frame(height: 48)
        .padding(.horizontal, 18)
        .contentShape(Rectangle())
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
        .overlay(alignment: .bottom) { Divider().padding(.leading, 44) }
    }

    private func subtitle(_ item: IndexedItem) -> String {
        if item.isFolder {
            if !item.canBrowse { return item.explanation }
            let suffix = item.folderNote.map { " · " + $0 } ?? ""
            return "\(item.count) 个文件" + suffix
        }
        if style == .folder {
            let date = item.modified.formatted(date: .abbreviated,time: .omitted)
            return item.selectable ? date : item.explanation + " · " + date
        }
        let parent = item.url.deletingLastPathComponent().path.shortPath
        if style == .review { return parent }
        if style == .smart { return item.explanation + " · " + parent }
        if style == .old {
            return "上次访问 \(item.accessed.formatted(date: .numeric,time: .omitted)) · \(parent)"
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
            Text(item.name.analysisName).font(.title2.bold()).lineLimit(2)
            Text(item.url.path).textSelection(.enabled).foregroundStyle(.secondary).lineLimit(4)
            Divider()
            LabeledContent("占用空间", value: item.sizeLabel)
            if !item.isFolder || item.canBrowse {
                LabeledContent("逻辑大小", value: (item.partial ? "≥ " : "") + diskSize(item.logical))
            }
            LabeledContent("上次修改", value: item.modified.formatted())
            LabeledContent("上次访问", value: item.accessed.formatted())
            if let note = item.folderNote { Text(note).foregroundStyle(.secondary) }
            if !item.explanation.isEmpty { Text(item.explanation).foregroundStyle(.secondary) }
            HStack {
                Button("在访达中显示") { reveal(item.url) }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 465)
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
        VStack(alignment: .leading, spacing: model.wholeMac ? 8 : 12) {
            if let pulse = model.pulse {
                Text(pulse.partial ? "扫描结果不完整" : "扫描详情").font(.title2.bold())
                ForEach(indexSummary, id: \.title) { item in
                    LabeledContent(item.title, value: item.value)
                }
                LabeledContent(model.wholeMac ? "统计文件" : "扫描到的文件", value: pulse.totals.files.formatted())
                LabeledContent("文件夹", value: pulse.directories.formatted())
                LabeledContent("占用空间",value: diskSize(pulse.totals.allocated))
                LabeledContent("逻辑大小",value: diskSize(pulse.totals.logical))
                if let change = model.changes {
                    LabeledContent("相比上次扫描（" + change.since.formatted(date: .omitted, time: .standard) + "）",
                                   value: (change.total > 0 ? "+" : change.total < 0 ? "−" : "") + diskSize(abs(change.total)))
                }
                LabeledContent("重复引用",value: pulse.duplicates.formatted())
                LabeledContent("已跳过符号链接",value: pulse.links.formatted())
                LabeledContent("未下载的云端项目",value: pulse.placeholders.formatted())
                LabeledContent("其他挂载点",value: pulse.mounts.formatted())
                if model.wholeMac {
                    LabeledContent("跳过的系统别名和挂载目录", value: pulse.omitted.formatted())
                }
                LabeledContent(pulse.failures > model.issues.count ? "读取失败（显示前 \(model.issues.count) 项）" : "读取失败",
                               value: pulse.failures.formatted())
                if !model.issues.isEmpty {
                    List(model.issues) { issue in
                        VStack(alignment: .leading) {
                            Text(issue.path.shortPath).lineLimit(1).truncationMode(.middle).help(issue.path)
                            Text(issue.reason).font(.caption).foregroundStyle(.secondary)
                        }
                    }.frame(minHeight: 80, idealHeight: 110, maxHeight: 126)
                }
                if model.wholeMac {
                    Text("已用空间含快照和不可读内容。文件按分配块相加，共享块可能重复计入。≥ 表示仅统计可读部分。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if model.issues.contains(where: { $0.code == EACCES || $0.code == EPERM }) {
                        Text("可在「系统设置 › 隐私与安全性」中检查文件访问权限，之后重新扫描。")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text("按磁盘分配块统计。共享块、快照和废纸篓可能影响实际可用空间。")
                        .font(.callout).foregroundStyle(.secondary)
                }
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
                    }.help("只复制分类统计，不含具体路径")
                    Spacer()
                    Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }.padding(22).frame(width: 480)
    }
}
