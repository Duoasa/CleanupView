import CleanupKit
import SwiftUI

/// Rows from the previous run have a distinct, display-only identity.
/// Once a live listing arrives, only live bytes contribute to the map.
struct StartupDirectory: View {
    let session: StartupSession
    @State private var hovered: Row.ID?

    private struct Row: Identifiable, Equatable {
        enum ID: Hashable {
            case saved(Int64)
            case live(Int64)
        }

        let id: ID
        let name: String
        let bytes: Int64
        let lowerBound: Bool
        let canEnter: Bool
        let symbol: String
        let finished: Bool
        let blocked: Bool
        let previous: StartupEntry?

        init(entry: StartupEntry, previous: StartupEntry?, historical: Bool, canNavigate: Bool) {
            id = historical ? .saved(entry.id) : .live(entry.id)
            name = entry.id < 0 && !entry.folder
                ? entry.name.analysisName + "（" + entry.files.formatted() + "）" : entry.name.analysisName
            bytes = entry.bytes
            lowerBound = entry.partial || !entry.finished
            canEnter = canNavigate && !historical && entry.id > 0 && entry.folder && !entry.blocked
            symbol = entry.blocked ? "lock" : (entry.folder ? "folder.fill" : "doc")
            finished = entry.finished
            blocked = entry.blocked
            self.previous = previous
        }

        // Don't format the entire 100-row preview on each progress tick.
        var caption: String {
            if blocked { return "无法读取" }
            let current = Self.size(bytes, partial: lowerBound)
            if case .saved = id { return "上次 " + current }
            if !finished, let previous {
                let old = "上次 " + Self.size(previous.bytes, partial: previous.partial || !previous.finished)
                return bytes > 0 ? current + " · " + old : old
            }
            if !finished && bytes == 0 { return "正在统计" }
            return finished && lowerBound ? current + " · 部分可读" : current
        }

        private static func size(_ bytes: Int64, partial: Bool) -> String {
            (partial ? "≥ " : "") + diskSize(bytes)
        }
    }

    private var rows: [Row] {
        guard !session.here.blocked else { return [] }
        let historical = session.showingPrevious
        guard let frame = historical ? session.previous : session.frame else { return [] }
        let previous = session.hasPrevious && !historical ? session.previous?.items : nil
        return frame.items.map { entry in
            let match = entry.folder && !entry.finished ? previous?.first { $0.folder && $0.name == entry.name } : nil
            return Row(entry: entry, previous: match, historical: historical, canNavigate: !session.spaceOnly)
        }
    }

    private var emptyMessage: String {
        if session.here.blocked { return "无法读取此目录" }
        if session.spaceOnly && session.frame == nil { return "无法载入空间图" }
        if session.frame == nil { return "正在读取目录…" }
        if !session.here.finished { return "正在统计目录占用…" }
        return session.here.partial ? "没有可读取的项目" : "此目录为空"
    }

    var body: some View {
        let entries = rows
        if entries.isEmpty {
            Text(emptyMessage)
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(spacing: 0) {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            DirectoryRow(entry: entry, index: index, highlight: hovered == entry.id,
                                         session: session, hovered: $hovered)
                                .equatable()
                        }
                    }.padding(.horizontal, 8).padding(.vertical, 5)
                }
                .frame(minWidth: 175, idealWidth: 206, maxWidth: 234)
                Divider()
                map(entries).padding(12)
            }
            .disabled(session.sealed)
        }
    }

    private struct DirectoryRow: View, Equatable {
        let entry: Row
        let index: Int
        let highlight: Bool
        let session: StartupSession
        @Binding var hovered: Row.ID?

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.entry == rhs.entry && lhs.index == rhs.index && lhs.highlight == rhs.highlight &&
                lhs.session === rhs.session
        }

        var body: some View {
            let caption = entry.caption
            StartupDirectory.action(for: entry, caption: caption, session: session) {
                HStack(spacing: 9) {
                    Image(systemName: entry.symbol).frame(width: 16)
                        .foregroundStyle(index < 30 ? mapColor(index) : .secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.name).lineLimit(1).truncationMode(.middle)
                        Text(caption).font(.caption).monospacedDigit()
                            .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                    }
                    Spacer(minLength: 0)
                    if entry.canEnter {
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 10).frame(height: 48)
                .background(highlight ? Color.accentColor.opacity(0.11) : .clear,
                            in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
            }
            .help(entry.name + " · " + caption)
            .onHover { entering in
                if entering { hovered = entry.id }
                else if hovered == entry.id { hovered = nil }
            }
        }
    }

    @ViewBuilder private static func action<Content: View>(for row: Row, caption: String, session: StartupSession, @ViewBuilder label: () -> Content) -> some View {
        if row.canEnter, case .live(let id) = row.id {
            Button { session.enter(id) } label: { label() }
                .buttonStyle(.plain)
                .accessibilityLabel(row.name + "，" + caption)
        } else {
            label()
        }
    }

    private func hover(_ entering: Bool, on id: Row.ID) {
        if entering { hovered = id }
        else if hovered == id { hovered = nil }
    }

    private func map(_ entries: [Row]) -> some View {
        let displayed = entries.prefix(30)
        let rest = entries.dropFirst(30).reduce(Int64(0)) { $0 + $1.bytes }
        return GeometryReader { proxy in
            let tiles = SpaceMap.tiles(bytes: displayed.map(\.bytes) + [rest], size: proxy.size)
            if tiles.isEmpty {
                Text(session.here.finished || session.showingPrevious ? "已读项目占用 0 B" : "正在统计占用…")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ZStack(alignment: .topLeading) {
                    ForEach(tiles) { tile in
                        if tile.rect.width > 4 && tile.rect.height > 4 {
                            let rect = tile.rect.insetBy(dx: 1.5, dy: 1.5)
                            if tile.id < displayed.count {
                                let row = displayed[tile.id]
                                let caption = row.caption
                                Self.action(for: row, caption: caption, session: session) {
                                    SpaceCell(title: row.name, bytes: row.bytes, rect: rect,
                                              color: mapColor(tile.id), partial: row.lowerBound,
                                              highlight: hovered == row.id)
                                }
                                .help(row.name + " · " + caption)
                                .onHover { hover($0, on: row.id) }
                                .position(x: rect.midX, y: rect.midY)
                            } else {
                                SpaceCell(title: "其他", bytes: rest, rect: rect, color: .secondary,
                                          partial: true, highlight: false)
                                    .position(x: rect.midX, y: rect.midY)
                            }
                        }
                    }
                }
            }
        }
    }
}
