import SwiftUI

/// Settings apply to the next scan, never to an open list of results.
struct CareScope: View {
    let session: CareSession
    @State private var expanded = Set<CareModule>([.cleanup])
    @State private var submenu = Set<String>()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment:.leading,spacing:17) {
            Text("扫描").font(.system(size:17,weight:.semibold)).frame(maxWidth:.infinity)
            Text("选择智能维护要扫描的项目").font(.system(size:14,weight:.semibold))
            HStack(spacing:12) {
                Label("智能维护",systemImage:"desktopcomputer")
                    .fontWeight(.semibold)
                    .padding(14)
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .background(.blue.opacity(0.65))
                    .padding(.top,10)
                    .frame(width:176)
                    .frame(maxHeight:.infinity,alignment:.top)
                    .background(.black.opacity(0.24))
                ScrollView {
                    VStack(alignment:.leading,spacing:9) {
                        ForEach(CareModule.allCases) { module in
                            let groups = session.data[module] ?? []
                            treeRow(module.title,groups,indent:0,open:expanded.contains(module)) {
                                CareIcon(module:module).frame(width:29,height:29)
                            } toggle: {
                                if !expanded.insert(module).inserted { expanded.remove(module) }
                            }
                            if expanded.contains(module) {
                                let sections = groups.reduce(into:[String]()) { list,g in
                                    if !list.contains(g.section) { list.append(g.section) }
                                }
                                ForEach(sections,id:\.self) { section in
                                    let rows = groups.filter { $0.section == section }
                                    let key = "\(module.id)-\(section)"
                                    treeRow(section,rows,indent:29,open:rows.count > 1 ? submenu.contains(key) : nil) {
                                        Image(systemName:rows.first?.symbol ?? "folder.fill").foregroundStyle(module.accent)
                                            .frame(width:27)
                                    } toggle: {
                                        if !submenu.insert(key).inserted { submenu.remove(key) }
                                    }
                                    if rows.count > 1 && submenu.contains(key) {
                                        ForEach(rows) { row in
                                            treeRow(row.name,[row],indent:58,open:nil) {
                                                Image(systemName:row.symbol).foregroundStyle(module.accent)
                                            } toggle: {}
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(14)
                }
                .frame(maxWidth:.infinity)
                .background(.black.opacity(0.24))
            }
            HStack {
                Text(session.hasScope ? "设置将在下次扫描时生效" : "请至少选择一项")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!session.hasScope)
            }
        }
        .interactiveDismissDisabled(!session.hasScope)
        .padding(20)
        .frame(width:716,height:548)
        .background(Color(white:0.17))
        .preferredColorScheme(.dark)
    }

    private func treeRow<Glyph:View>(_ label: String, _ groups: [CareGroup], indent: CGFloat, open: Bool?,
                                     @ViewBuilder glyph: () -> Glyph, toggle: @escaping () -> Void) -> some View {
        let count = groups.filter { !session.excluded.contains($0.id) }.count
        let symbol = count == 0 ? "square" : (count == groups.count ? "checkmark.square.fill" : "minus.square.fill")
        return HStack(spacing:10) {
            if let open {
                Button(action:toggle) {
                    Image(systemName:open ? "chevron.down" : "chevron.right").font(.system(size:11,weight:.bold))
                        .frame(width:16,height:26).contentShape(Rectangle())
                }.accessibilityLabel(open ? "收起" : "展开")
            } else { Color.clear.frame(width:16,height:24) }
            Button {
                session.include(groups,enabled:count < groups.count)
            } label: {
                HStack(spacing:10) {
                    Image(systemName:symbol).font(.system(size:16)).symbolRenderingMode(.palette)
                        .foregroundStyle(count == 0 ? Color.secondary : Color.white,Color.blue)
                    glyph()
                    Text(label).font(.system(size:13.5,weight:indent == 0 ? .semibold : .regular))
                }
                .contentShape(Rectangle())
            }
            .accessibilityValue(count == 0 ? "未选" : count == groups.count ? "已选" : "部分已选")
            Spacer(minLength:0)
        }
        .buttonStyle(.plain)
        .padding(.leading,indent)
        .frame(minHeight:32)
    }
}

struct CareActivity: View {
    let session: CareSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text("智能维护日志").font(.title2.weight(.semibold))
            if session.history.isEmpty {
                ContentUnavailableView("还没有运行记录",systemImage:"clock")
            } else {
                ScrollView {
                    VStack(spacing:0) {
                        ForEach(session.history) { entry in
                            HStack(spacing:10) {
                                CareIcon(module:entry.module).frame(width:27,height:27)
                                Text(entry.title)
                                Spacer()
                                Text(entry.amount > 0 ? diskSize(entry.amount) : "\(entry.count) 项")
                                    .monospacedDigit().foregroundStyle(.secondary)
                                Image(systemName:"checkmark.circle.fill").foregroundStyle(.green)
                            }
                            .padding(.vertical,9)
                            Divider()
                        }
                    }
                }
            }
            HStack {
                Text("样本模式 · 未对这台 Mac 做任何更改").foregroundStyle(.secondary)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width:550,height:435)
    }
}
