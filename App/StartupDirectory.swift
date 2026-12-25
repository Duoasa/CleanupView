import CleanupKit
import SwiftUI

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
            symbol = entry.blocked ? "lock.fill" : (entry.folder ? "folder.fill" : "doc.fill")
            finished = entry.finished
            blocked = entry.blocked
            self.previous = previous
        }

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
                .font(.system(size: 13))
                .foregroundStyle(TE.inkSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(spacing: 12) {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            DirectoryRow(entry: entry, index: index, highlight: hovered == entry.id,
                                         session: session, hovered: $hovered)
                                .equatable()
                        }
                    }
                    .padding(7)
                }
                .scrollIndicators(.hidden)
                .frame(minWidth: 204, idealWidth: 228, maxWidth: 252)
                .background(TE.panelWell, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.black.opacity(0.14), lineWidth: 0.9))

                map(entries)
                    .padding(7)
                    .background(TE.panelWell, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.black.opacity(0.14), lineWidth: 0.9))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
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
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(index < 30 ? mapColor(index) : TE.inkMuted)
                        .frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(highlight ? .white : TE.ink)
                            .lineLimit(1).truncationMode(.middle)
                        Text(caption)
                            .font(.system(size: 10.5, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(highlight ? Color.white.opacity(0.76) : TE.inkSecondary)
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                    Spacer(minLength: 0)
                    if entry.canEnter {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(highlight ? TE.orange : TE.inkMuted)
                    } else if entry.blocked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(TE.inkMuted)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            highlight
                                ? LinearGradient(colors: [TE.keycapDarkTop, TE.keycapDarkBottom], startPoint: .top, endPoint: .bottom)
                                : LinearGradient(colors: [TE.keycapTop, TE.keycapBottom], startPoint: .top, endPoint: .bottom)
                        )
                )
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.black.opacity(highlight ? 0.5 : 0.12), lineWidth: 0.8))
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
        let total = max(Int64(1), displayed.reduce(Int64(0)) { $0 + $1.bytes } + rest)
        return GeometryReader { proxy in
            let tiles = SpaceMap.tiles(bytes: displayed.map(\.bytes) + [rest], size: proxy.size)
            if tiles.isEmpty {
                Text(session.here.finished || session.showingPrevious ? "已读项目占用 0 B" : "正在统计占用…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(TE.inkSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ZStack(alignment: .topLeading) {
                    ForEach(tiles) { tile in
                        if tile.rect.width > 5 && tile.rect.height > 5 {
                            let rect = tile.rect.insetBy(dx: 2.5, dy: 2.5)
                            if tile.id < displayed.count {
                                let row = displayed[tile.id]
                                let caption = row.caption
                                Self.action(for: row, caption: caption, session: session) {
                                    SpaceCell(title: row.name, bytes: row.bytes, rect: rect,
                                              color: mapColor(tile.id), partial: row.lowerBound,
                                              highlight: hovered == row.id,
                                              share: Double(row.bytes) / Double(total))
                                }
                                .help(row.name + " · " + caption)
                                .onHover { hover($0, on: row.id) }
                                .position(x: rect.midX, y: rect.midY)
                            } else {
                                SpaceCell(title: "其他", bytes: rest, rect: rect, color: Color(white: 0.45),
                                          partial: true, highlight: false,
                                          share: Double(rest) / Double(total))
                                    .position(x: rect.midX, y: rect.midY)
                            }
                        }
                    }
                }
            }
        }
    }
}
