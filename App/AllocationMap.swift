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
        HStack(spacing: 12) {
            if model.wholeMac {
                directoryList
                    .frame(minWidth: 204, idealWidth: 228, maxWidth: 252)
                    .background(TE.panelWell, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.black.opacity(0.14), lineWidth: 0.9))
            }
            map(entries)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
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
                LazyVStack(spacing: 4) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let isFocused = focused == item.id
                        HStack(spacing: 9) {
                            if item.selectable {
                                Button {
                                    model.select([item.id], !item.picked)
                                } label: {
                                    HardwareCheckbox(mark: item.picked ? .checked : .unchecked)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("选择" + item.name)
                            } else if item.canBrowse {
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(index < 30 && item.allocated > 0 ? mapColor(index) : TE.inkMuted)
                                    .frame(width: 9, height: 9)
                            } else {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 10))
                                    .frame(width: 14)
                                    .foregroundStyle(TE.inkMuted)
                            }

                            Button { open(item) } label: {
                                HStack(spacing: 5) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name.analysisName)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(isFocused ? .white : TE.ink)
                                            .lineLimit(1).truncationMode(.middle)
                                        Text(item.sizeLabel)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .monospacedDigit()
                                            .foregroundStyle(isFocused ? Color.white.opacity(0.78) : TE.inkSecondary)
                                    }
                                    Spacer(minLength: 0)
                                    if item.canBrowse {
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(isFocused ? TE.orange : TE.inkMuted)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(
                                    isFocused
                                        ? LinearGradient(colors: [TE.keycapDarkTop, TE.keycapDarkBottom], startPoint: .top, endPoint: .bottom)
                                        : LinearGradient(colors: [TE.keycapTop, TE.keycapBottom], startPoint: .top, endPoint: .bottom)
                                )
                        )
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.black.opacity(isFocused ? 0.5 : 0.12), lineWidth: 0.8))
                        .help(item.url.path)
                        .onHover { hover($0, on: item) }
                        .contextMenu { actions(for: item) }
                    }
                    if model.rows.hasNext {
                        Button("在列表中查看全部") { model.showMap = false }
                            .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                            .padding(.vertical, 8)
                    }
                }
                .padding(7)
            }
            .scrollIndicators(.hidden)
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
                        Label(selected.name, systemImage: selected.isFolder ? "folder.fill" : "doc.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(TE.ink)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(selected.sizeLabel)
                            .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(TE.orange)
                            .monospacedDigit()
                    } else {
                        Text("按实际占用显示前 30 项，点按色块进入下一级。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(TE.inkSecondary)
                        Spacer()
                    }
                }
                .frame(height: 20)
            }
            if entries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "square.grid.2x2").font(.system(size: 26, weight: .light)).foregroundStyle(TE.inkMuted)
                    Text("没有可统计的占用").font(.system(size: 13)).foregroundStyle(TE.inkSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { proxy in
                    let total = max(Int64(1), entries.reduce(0) { $0 + $1.allocated } + rest)
                    let layout = SpaceMap.tiles(bytes: entries.map(\.allocated) + [rest], size: proxy.size)
                    ZStack(alignment: .topLeading) {
                        ForEach(layout) { tile in
                            let rect = tile.rect.insetBy(dx: 2.5, dy: 2.5)
                            if tile.rect.width > 5 && tile.rect.height > 5 {
                                if tile.id < entries.count {
                                    let entry = entries[tile.id]
                                    node(entry, rect, mapColor(tile.id), share: Double(entry.allocated) / Double(total))
                                        .position(x: rect.midX, y: rect.midY)
                                } else {
                                    Button { model.showMap = false } label: {
                                        SpaceCell(title: "其他", bytes: rest, rect: rect, color: Color(white: 0.45),
                                                  partial: model.trail.last?.partial == true, highlight: false,
                                                  share: Double(rest) / Double(total))
                                    }
                                    .buttonStyle(.plain)
                                    .help("其他项目 · " + diskSize(rest) + "，在列表中查看")
                                    .position(x: rect.midX, y: rect.midY)
                                }
                            }
                        }
                    }
                }
                .padding(7)
                .background(TE.panelWell, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.black.opacity(0.14), lineWidth: 0.9))
            }
        }
    }

    private func open(_ item: IndexedItem) {
        if item.canBrowse { focused = nil; model.openFolder(item) }
        else { inspect(item) }
    }

    private func hover(_ entering: Bool, on item: IndexedItem) {
        if entering { focused = item.id } else if focused == item.id { focused = nil }
    }

    private func node(_ item: IndexedItem, _ rect: CGRect, _ color: Color, share: Double) -> some View {
        Button { open(item) } label: {
            SpaceCell(title: item.name.analysisName, bytes: item.allocated, rect: rect, color: color,
                      partial: item.partial, highlight: focused == item.id, share: share)
                .overlay(alignment: .bottomTrailing) {
                    if item.picked, rect.width > 50, rect.height > 50 {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.white)
                            .padding(8)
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
            Button(item.picked ? "取消选择" : "选择文件") { model.select([item.id], !item.picked) }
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
