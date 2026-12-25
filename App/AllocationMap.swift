import AppKit
import CleanupKit
import SwiftUI

struct AllocationMap: View {
    let model: ReviewModel
    let inspect: (IndexedItem) -> Void
    @Environment(Workspace.self) private var workspace
    @State private var focused: Int64?
    @State private var pin: URL?
    private var displayed: [IndexedItem] { Array(model.rows.items.prefix(30).filter { $0.allocated > 0 }) }

    var body: some View {
        let entries = displayed
        HStack(spacing: 0) {
            if model.wholeMac {
                directoryList
                    .frame(minWidth: 175, idealWidth: 206, maxWidth: 234)
                Divider()
            }
            map(entries)
        }
        .onChange(of: model.rows.items.first?.id) { focused = nil }
        .alert("加入保留列表？", isPresented: Binding(get: { pin != nil }, set: { if !$0 { pin = nil } }),
               presenting: pin) { url in
            Button("取消", role: .cancel) {}
            Button("加入") { workspace.updateExclusions(workspace.protectedPaths + [url.path]) }
        } message: { url in
            Text("将保留“\(url.lastPathComponent)”。当前扫描结果会关闭。")
        }
    }

    private var directoryList: some View {
        let items = model.rows.items
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        HStack(spacing: 9) {
                            if item.selectable {
                                Toggle("选择" + item.name, isOn: Binding(get: { item.picked },
                                    set: { model.select([item.id], $0) }))
                                .toggleStyle(.checkbox).labelsHidden()
                            } else {
                                Image(systemName: item.canBrowse ? "folder.fill" : "lock")
                                    .frame(width: 16)
                                    .foregroundStyle(index < 30 && item.allocated > 0 ? mapColor(index) : .secondary)
                            }
                            Button { open(item) } label: {
                                HStack(spacing: 5) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.name.analysisName).lineLimit(1).truncationMode(.middle)
                                        Text(item.sizeLabel).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                    if item.canBrowse {
                                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                                    }
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10).frame(height: 48)
                        .background(focused == item.id ? Color.accentColor.opacity(0.11) : .clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                        .help(item.url.path)
                        .onHover { hover($0, on: item) }
                        .contextMenu { actions(for: item) }
                    }
                    if model.rows.hasNext {
                        Button("在列表中查看全部") { model.showMap = false }.buttonStyle(.link).padding(10)
                    }
                }.padding(.horizontal, 8).padding(.vertical, 5)
            }
            .onChange(of: items.first?.id) {
                if let target = model.returnTarget { reader.scrollTo(target, anchor: .center) }
                else if let first = items.first { reader.scrollTo(first.id, anchor: .top) }
            }
        }
    }

    private func map(_ entries: [IndexedItem]) -> some View {
        let rest = max(0, (model.trail.last?.allocated ?? 0) - entries.reduce(0) { $0 + $1.allocated })
        return VStack(spacing: 8) {
            if !model.wholeMac {
                HStack {
                    if let selected = entries.first(where: { $0.id == focused }) {
                        Label(selected.name,systemImage: selected.isFolder ? "folder" : "doc")
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(selected.sizeLabel).monospacedDigit()
                    } else {
                        Text("按实际占用显示前 30 项。点按文件夹可进入下一级。")
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer()
                    }
                }.frame(height: 23)
            }
            if entries.isEmpty {
                ContentUnavailableView("没有可统计的占用", systemImage: "square.grid.2x2")
            } else {
                GeometryReader { proxy in
                    let layout = SpaceMap.tiles(bytes: entries.map(\.allocated) + [rest], size: proxy.size)
                    ZStack(alignment: .topLeading) {
                        ForEach(layout) { tile in
                            let rect = tile.rect.insetBy(dx: 1.5,dy: 1.5)
                            if tile.rect.width > 4 && tile.rect.height > 4 {
                                if tile.id < entries.count {
                                    node(entries[tile.id], rect, mapColor(tile.id))
                                        .position(x: rect.midX, y: rect.midY)
                                } else {
                                    Button { model.showMap = false } label: {
                                        SpaceCell(title: "其他", bytes: rest, rect: rect, color: .secondary,
                                                  partial: model.trail.last?.partial == true, highlight: false)
                                    }
                                    .buttonStyle(.plain)
                                    .help("其他项目 · " + diskSize(rest) + "，在列表中查看")
                                    .position(x: rect.midX,y: rect.midY)
                                }
                            }
                        }
                    }
                }
            }
        }.padding(model.wholeMac ? 12 : 0).padding(.horizontal, model.wholeMac ? 0 : 18)
            .padding(.bottom, model.wholeMac ? 0 : 13)
    }

    private func open(_ item: IndexedItem) {
        if item.canBrowse { focused = nil; model.openFolder(item) }
        else { inspect(item) }
    }

    private func hover(_ entering: Bool, on item: IndexedItem) {
        if entering { focused = item.id } else if focused == item.id { focused = nil }
    }

    private func node(_ item: IndexedItem, _ rect: CGRect, _ color: Color) -> some View {
        Button { open(item) } label: {
            SpaceCell(title: item.name.analysisName, bytes: item.allocated, rect: rect, color: color,
                      partial: item.partial, highlight: focused == item.id)
                .overlay(alignment: .bottomTrailing) {
                    if item.picked, rect.width > 50, rect.height > 50 {
                        Image(systemName: "checkmark.circle.fill").padding(8)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.name.analysisName + "，" + item.sizeLabel)
        .help(item.name.analysisName + " · " + item.sizeLabel)
        .onHover { hover($0, on: item) }
        .contextMenu { actions(for: item) }
    }

    @ViewBuilder private func actions(for item: IndexedItem) -> some View {
        if item.canBrowse { Button("打开文件夹") { open(item) } }
        if item.selectable {
            Button(item.picked ? "取消选择" : "选择文件") { model.select([item.id],!item.picked) }
        }
        Button("显示简介") { inspect(item) }
        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        Button("复制路径") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.url.path, forType: .string)
        }
        Divider()
        Button("加入保留列表…") { pin = item.url }.disabled(workspace.busy)
    }
}
