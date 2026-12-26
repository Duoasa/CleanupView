import SwiftUI

/// A drill-down on the same selection as the Smart Care tiles. A folder is
/// just a view over its leaves, never a second item in the selection total.
struct CareManager: View {
    let session: CareSession
    let module: CareModule
    let close: () -> Void

    @State private var sectionName: String?
    @State private var groupID: String?
    @State private var path = [CareItem]()
    @State private var sort = Order.size
    @State private var searching = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    private enum Order: String, CaseIterable {
        case size = "大小"
        case name = "名称"
        case suggested = "推荐"
    }

    private var title: String {
        switch module {
        case .cleanup: "清理管理器"
        case .protection: "保护管理器"
        case .performance: "性能管理器"
        case .applications: "应用程序管理器"
        case .clutter: "杂物管理器"
        }
    }

    private var tint: Color {
        switch module {
        case .cleanup: Color(red: 0.35, green: 0.57, blue: 0.21)
        case .protection: Color(red: 0.78, green: 0.24, blue: 0.58)
        case .performance: Color(red: 0.90, green: 0.46, blue: 0.13)
        case .applications: Color(red: 0.24, green: 0.43, blue: 0.83)
        case .clutter: Color(red: 0.14, green: 0.57, blue: 0.58)
        }
    }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let all = session.groups(for: module)
        let groups = term.isEmpty ? all : all.filter { !matchedItems(in: $0).isEmpty }
        let sections = groups.reduce(into: [String]()) { names, group in
            if !names.contains(group.section) { names.append(group.section) }
        }
        let currentSection = sections.first(where: { $0 == sectionName }) ?? sections.first
        let currentGroups = groups.filter { $0.section == currentSection }
        let current = currentGroups.first(where: { $0.id == groupID }) ?? currentGroups.first
        let selected = all.flatMap(\.items).flatMap(\.leaves).filter { session.isSelected($0) }

        VStack(spacing: 0) {
            toolbar
            Divider()
            GeometryReader { proxy in
                let width = proxy.size.width
                let hasSections = module == .cleanup || Set(all.map(\.section)).count > 1
                let hasGroups = hasSections || all.count > 1
                HStack(spacing: 0) {
                    if hasSections {
                        sectionsList(sections, selected: currentSection)
                            .frame(width: width * 0.233)
                        Divider()
                    }
                    if hasGroups {
                        groupsList(currentGroups, selected: current)
                            .frame(width: max(224, width * (hasSections ? 0.272 : 0.325)))
                        Divider()
                    }
                    if let current {
                        itemsPane(current)
                            .id(current.id)
                    } else {
                        emptyResults
                    }
                }
            }
            footer(selected)
        }
        .font(.system(size: 13.5))
        .foregroundStyle(ManagerInk.text)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .environment(\.colorScheme, .light)
        .tint(ManagerInk.accent)
        .onChange(of: query) { _, _ in path.removeAll() }
        .onExitCommand {
            if searching { hideSearch() }
            else if !path.isEmpty { path.removeLast() }
            else { close() }
        }
    }

    private var toolbar: some View {
        ZStack {
            Text(title).fontWeight(.semibold)
            HStack(spacing: 18) {
                Button(action: close) {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(ManagerInk.accent)
                        Text("返回")
                    }
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                Spacer(minLength: 0)
                if searching {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                        TextField("搜索项目", text: $query)
                            .textFieldStyle(.plain)
                            .focused($searchFocused)
                            .foregroundStyle(ManagerInk.text)
                            .onAppear { searchFocused = true }
                        Button(action: hideSearch) { Image(systemName: "xmark.circle.fill") }
                            .accessibilityLabel("关闭搜索")
                    }
                    .foregroundStyle(ManagerInk.muted)
                    .padding(.horizontal, 8)
                    .frame(width: 174, height: 28)
                    .background(ManagerInk.hover, in: RoundedRectangle(cornerRadius: 7))
                } else {
                    Button { searching = true } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(ManagerInk.accent)
                            .frame(width: 25, height: 32)
                    }
                    .keyboardShortcut("f")
                    .accessibilityLabel("搜索")
                }
                Menu {
                    Picker("排序方式", selection: $sort) {
                        ForEach(Order.allCases, id: \.self) { choice in
                            Text(choice.rawValue).tag(choice)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    HStack(spacing: 5) {
                        Text("排序方式")
                        Text(sort.rawValue).foregroundStyle(ManagerInk.accent)
                        chevronDown
                    }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .fontWeight(.medium)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 27)
        .frame(height: 55)
    }

    private var chevronDown: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(ManagerInk.accent)
    }

    private func hideSearch() {
        searchFocused = false
        query = ""
        searching = false
    }

    private func sectionsList(_ sections: [String], selected: String?) -> some View {
        ScrollView {
            VStack(spacing: 6) {
                ForEach(sections, id: \.self) { section in
                    let active = section == selected
                    Button {
                        sectionName = section
                        groupID = nil
                        path.removeAll()
                    } label: {
                        Text(section)
                            .fontWeight(active ? .semibold : .regular)
                            .foregroundStyle(active ? ManagerInk.text : ManagerInk.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 13)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: 39)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ManagerRow(selected: active))
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 24)
        }
    }

    private func groupsList(_ groups: [CareGroup], selected: CareGroup?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                if let selected {
                    explanation(selected.section, text: sectionSummary(selected))
                        .padding(.horizontal, 13)
                        .padding(.bottom, 13)
                }
                ForEach(groups) { group in
                    let items = matchedItems(in: group).flatMap(\.leaves)
                    let checked = items.filter { session.isSelected($0) }
                    let active = group.id == selected?.id
                    Button {
                        sectionName = group.section
                        groupID = group.id
                        path.removeAll()
                    } label: {
                        HStack(spacing: 10) {
                            ManagerIcon(symbol: group.symbol, tint: tint)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(group.name).fontWeight(.medium)
                                Text(summary(items)).font(.system(size: 11.5))
                                    .foregroundStyle(ManagerInk.secondary)
                            }
                            Spacer(minLength: 0)
                            if !checked.isEmpty {
                                Text(summary(checked))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 3)
                                    .background(ManagerInk.accent, in: RoundedRectangle(cornerRadius: 5))
                                    .fixedSize()
                            }
                        }
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .frame(height: 63)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(ManagerRow(selected: active))
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 16)
            .padding(.vertical, 28)
        }
        .id(selected?.section)
    }

    private func sectionSummary(_ group: CareGroup) -> String {
        if group.section.contains("邮件") { return "邮件中的本地附件副本，需要时可重新下载。" }
        if group.section.contains("废纸篓") { return "查看已移到废纸篓但仍占用空间的项目。" }
        switch module {
        case .cleanup: return "这些多余的文件会占用储存空间，并可能影响 Mac 的运行速度。"
        case .protection: return "检查本次扫描发现的项目，选择需要处理的威胁。"
        case .performance: return "选择适合本次维护的任务，帮助 Mac 保持流畅运行。"
        case .applications: return "检查应用程序可用的更新，选择要安装的版本。"
        case .clutter: return "检查重复的下载项目，保留你需要的副本。"
        }
    }

    private func explanation(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            if !text.isEmpty {
                Text(text)
                    .lineSpacing(3)
                    .foregroundStyle(ManagerInk.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Search across all sections, but never expand a matching leaf to all
    /// its siblings when the user chooses "select all" in a filtered view.
    private func matchedItems(in group: CareGroup) -> [CareItem] {
        let needle = term
        guard !needle.isEmpty else { return group.items }
        if group.name.localizedCaseInsensitiveContains(needle)
            || group.section.localizedCaseInsensitiveContains(needle) { return group.items }
        func matches(_ item: CareItem) -> [CareItem] {
            if item.name.localizedCaseInsensitiveContains(needle)
                || item.detail.localizedCaseInsensitiveContains(needle) { return [item] }
            return item.children.flatMap { matches($0) }
        }
        return group.items.flatMap { matches($0) }
    }

    private func ordered(_ items: [CareItem]) -> [CareItem] {
        items.sorted { lhs, rhs in
            if sort == .size, lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            if sort == .suggested, lhs.recommended != rhs.recommended { return lhs.recommended }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private func itemsPane(_ group: CareGroup) -> some View {
        let displayed = ordered(path.last?.children ?? matchedItems(in: group))
        let leaves = displayed.flatMap(\.leaves)
        return VStack(alignment: .leading, spacing: 0) {
            if let folder = path.last {
                Button { path.removeLast() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold))
                        Text(path.dropLast().last?.name ?? group.name)
                    }
                    .foregroundStyle(ManagerInk.accent).lineLimit(1)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 12)
                explanation(folder.name, text: folder.detail)
            } else {
                explanation(group.name, text: group.summary)
            }
            selectionMenu(leaves)
                .padding(.top, 21)
                .padding(.bottom, 10)
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(displayed) { item in itemRow(item) }
                }
                .padding(.bottom, 12)
            }
            .padding(.horizontal, -10)
            .id(path.last?.id)
            .transition(.opacity)
        }
        .padding(.horizontal, 25)
        .padding(.top, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(reducedMotion ? nil : .easeInOut(duration: 0.16), value: path.last?.id)
    }

    private func selectionMenu(_ leaves: [CareItem]) -> some View {
        let count = leaves.filter { session.isSelected($0) }.count
        let recommended = leaves.allSatisfy { session.isSelected($0) == $0.recommended }
        let choice = count == 0 ? "无" : count == leaves.count ? "全部" : recommended ? "推荐" : "自定义"
        return HStack(spacing: 6) {
            Text("选择").fontWeight(.medium)
            Menu {
                Button("全部") { session.setSelection(leaves, mode: .all) }
                Button("推荐") { session.setSelection(leaves, mode: .recommended) }
                Button("全不选") { session.setSelection(leaves, mode: .none) }
            } label: {
                HStack(spacing: 4) {
                    Text(choice).fontWeight(.semibold)
                    chevronDown
                }
                .foregroundStyle(ManagerInk.accent)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(leaves.isEmpty)
        }
    }

    private func itemRow(_ item: CareItem) -> some View {
        let leaves = item.leaves
        let checked = leaves.filter { session.isSelected($0) }.count
        let full = checked > 0 && checked == leaves.count
        let nested = !item.children.isEmpty
        let toggle = {
            if nested { session.setSelection(leaves, mode: full ? .none : .all) }
            else { session.toggle(item) }
        }
        return HStack(spacing: 0) {
            Button(action: toggle) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(checked == 0 ? Color.white : ManagerInk.accent)
                    .overlay {
                        if checked == 0 {
                            RoundedRectangle(cornerRadius: 4).strokeBorder(.black.opacity(0.28))
                        } else {
                            Image(systemName: full ? "checkmark" : "minus")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 16, height: 16)
                    .frame(width: 39, height: 58)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel((full ? "取消选择" : "选择") + item.name)
            .accessibilityValue("已选 \(checked) 项，共 \(leaves.count) 项")

            Button {
                if nested { path.append(item) }
                else { toggle() }
            } label: {
                HStack(spacing: 12) {
                    ManagerItemIcon(symbol: item.symbol, color: tint, folder: nested)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name)
                            .fontWeight(.medium)
                            .truncationMode(.middle)
                        if !nested && !item.detail.isEmpty {
                            Text(item.detail)
                                .font(.system(size: 11.5))
                                .foregroundStyle(ManagerInk.muted)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 0)
                    if item.recommended {
                        Image(systemName: "sparkle")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(ManagerInk.accent)
                            .frame(width: 21, height: 21)
                            .background(ManagerInk.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
                            .help("推荐选择")
                    }
                    if item.bytes > 0 {
                        Text(diskSize(item.bytes))
                            .font(.system(size: 12))
                            .foregroundStyle(ManagerInk.secondary)
                            .monospacedDigit()
                            .frame(minWidth: 55, alignment: .trailing)
                            .fixedSize()
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(ManagerInk.accent)
                        .opacity(nested ? 1 : 0)
                }
                .lineLimit(1)
                .padding(.trailing, 17)
                .frame(height: 66)
                .contentShape(Rectangle())
            }
            .buttonStyle(ManagerRow(selected: false))
            .help(item.detail.isEmpty ? item.name : item.detail)
        }
    }

    private func summary(_ items: [CareItem]) -> String {
        let bytes = items.reduce(Int64.zero) { $0 + $1.bytes }
        return bytes > 0 ? diskSize(bytes) : "\(items.count) 项"
    }

    private func footer(_ selected: [CareItem]) -> some View {
        let bytes = selected.reduce(Int64.zero) { $0 + $1.bytes }
        return HStack(spacing: 9) {
            Text("已选择 \(selected.count) 项").fontWeight(.medium)
            if bytes > 0 || module == .cleanup || module == .clutter {
                Divider().frame(height: 16)
                Text(diskSize(bytes)).foregroundStyle(ManagerInk.secondary)
            }
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity)
        .frame(height: 66)
        .overlay(alignment: .trailing) {
            Button("完成", action: close)
                .buttonStyle(ManagerDone())
                .keyboardShortcut(.defaultAction)
                .padding(.trailing, 16)
        }
        .background(Color(red: 0.968, green: 0.968, blue: 0.979))
        .overlay(alignment: .top) { Divider().opacity(0.5) }
    }

    private var emptyResults: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass").font(.system(size: 26))
            Text("没有匹配的项目")
            if !term.isEmpty { Button("清除搜索", action: hideSearch) }
        }
        .foregroundStyle(ManagerInk.muted)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private enum ManagerInk {
    static let text = Color(white: 0.078)
    static let secondary = Color(white: 0.327)
    static let muted = Color(white: 0.444)
    static let accent = Color(red: 0.653, green: 0.303, blue: 0.616)
    static let selected = Color(red: 0.901, green: 0.9, blue: 0.931)
    static let hover = Color(red: 0.953, green: 0.951, blue: 0.965)
}

private struct ManagerRow: ButtonStyle {
    let selected: Bool
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let fill = selected || configuration.isPressed ? ManagerInk.selected : hovered ? ManagerInk.hover : .clear
        configuration.label
            .background(fill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .onHover { hovered = $0 }
    }
}

private struct ManagerDone: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(.white)
            .frame(minWidth: 67, minHeight: 39)
            .background {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(.linearGradient(colors: [
                        Color(red: 0.757, green: 0.299, blue: 0.692),
                        Color(red: 0.568, green: 0.154, blue: 0.499)
                    ], startPoint: .top, endPoint: .bottom))
                    .brightness(configuration.isPressed ? -0.09 : hovered ? 0.045 : 0)
            }
            .onHover { hovered = $0 }
    }
}

private struct ManagerIcon: View {
    let symbol: String
    let tint: Color

    var body: some View {
        Circle()
            .fill(tint)
            .overlay {
                Circle().fill(.linearGradient(colors: [.white.opacity(0.44), .clear, .black.opacity(0.41)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay {
                Image(systemName: symbol)
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white.opacity(0.95))
            }
            .frame(width: 33, height: 33)
            .shadow(color: tint.opacity(0.18), radius: 1, y: 2)
    }
}

private struct ManagerItemIcon: View {
    let symbol: String
    let color: Color
    let folder: Bool

    var body: some View {
        Group {
            if folder || symbol.hasPrefix("folder") {
                Image(systemName: "folder.fill")
                    .font(.system(size: 31))
                    .foregroundStyle(.linearGradient(colors: [
                        Color(red: 0.69, green: 0.88, blue: 0.99),
                        Color(red: 0.42, green: 0.66, blue: 0.85)
                    ], startPoint: .top, endPoint: .bottom))
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.white)
                    .overlay {
                        Image(systemName: symbol)
                            .font(.system(size: 19, weight: .semibold))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(color)
                    }
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.black.opacity(0.09)))
            }
        }
        .frame(width: 34, height: 34)
        .shadow(color: .black.opacity(0.14), radius: 1, y: 1)
        .accessibilityHidden(true)
    }
}
