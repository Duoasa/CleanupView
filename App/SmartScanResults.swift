import CleanupKit
import SwiftUI

struct SmartScanResults: View {
    let model: ReviewModel
    let showDetails: () -> Void
    @Environment(Workspace.self) private var workspace
    private var hasChoices: Bool { model.groups.contains { $0.eligibleFiles > 0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            if model.groups.isEmpty {
                Text("没有找到匹配的项目")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 96)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(model.groups) { group in
                            ResultCategory(group: group, model: model)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: CGFloat(model.groups.count) * 62 - 6)
            }
            if hasChoices {
                footer
            } else {
                Button("更改扫描范围") { workspace.panel = .scanScope }
                    .buttonStyle(ScanButtonStyle())
                    .frame(maxWidth: .infinity)
                    .disabled(workspace.busy)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Text("扫描完成").font(.system(size: 23, weight: .semibold))
                Spacer()
                Button("重新扫描", systemImage: "arrow.clockwise") { model.requestRescan(workspace) }
                    .disabled(workspace.busy || !model.canEdit)
                    .help("重新扫描 ⌘R")
                Button("返回首页", systemImage: "xmark.circle.fill") { model.invalidate() }
                    .labelStyle(.iconOnly).font(.system(size: 17))
                    .help("关闭本次结果，返回首页")
                    .disabled(!model.canEdit)
            }
            HStack(spacing: 10) {
                let partial = model.pulse?.partial == true
                if hasChoices {
                    Text("可选 \(diskSize(model.groups.reduce(0) { $0 + $1.available }))")
                        .foregroundStyle(.secondary)
                }
                Button(partial ? "部分可读" : "扫描详情",
                       systemImage: partial ? "exclamationmark.triangle" : "info.circle",
                       action: showDetails)
                    .foregroundStyle(partial ? Color.orange : .secondary)
                Spacer()
                if hasChoices {
                    Button("扫描范围", systemImage: "slider.horizontal.3") { workspace.panel = .scanScope }
                        .disabled(workspace.busy || !model.canEdit)
                }
            }
            .font(.system(size: 12))
        }
        .buttonStyle(.plain)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(diskSize(model.total.bytes))
                    .font(.system(size: 21, weight: .semibold)).monospacedDigit()
                HStack(spacing: 10) {
                    Button {
                        model.review()
                    } label: {
                        HStack(spacing: 3) {
                            Text("已选 \(model.total.count) 项")
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium))
                        }
                    }
                    .foregroundStyle(.secondary)
                    .help("检查所选项")
                    .disabled(model.total.count == 0)
                    Button("推荐") { model.resetSelection(suggested: true) }
                        .help("仅选建议项")
                    Button("全不选") { model.resetSelection(suggested: false) }
                        .disabled(model.total.count == 0)
                }
                .font(.system(size: 12))
                .buttonStyle(.plain)
            }
            .lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 0)
            MoveSelectionButton(model: model)
                .buttonStyle(ScanButtonStyle(width: 138))
        }
        .disabled(!model.canEdit)
    }
}

private struct ResultCategory: View {
    let group: IndexGroup
    let model: ReviewModel
    @State private var hovered = false

    private var selectable: Bool { group.eligibleFiles > 0 }
    private var selected: Bool { group.selectedFiles == group.eligibleFiles }
    private var mark: String {
        if selected { return "checkmark.square.fill" }
        return group.selectedFiles > 0 ? "minus.square.fill" : "square"
    }

    var body: some View {
        HStack(spacing: 0) {
            if selectable {
                Button {
                    model.toggleCategory(group.id, !selected)
                } label: {
                    Image(systemName: mark)
                        .font(.system(size: 16))
                        .foregroundStyle(.white.opacity(group.selectedFiles == 0 ? 0.5 : 0.92))
                        .frame(width: 42, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel((selected ? "取消选择" : "全选") + group.id.groupName)
                .accessibilityValue("已选 \(group.selectedFiles) 项，共 \(group.eligibleFiles) 项可选")
            } else {
                Image(systemName: "lock").frame(width: 42)
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
            Button {
                model.openGroup(group)
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(group.id.groupName).font(.system(size: 13, weight: .medium))
                        Group {
                            if selectable {
                                Text("已选 \(group.selectedFiles) / \(group.eligibleFiles) 项")
                            } else {
                                Text("仅查看 · \(group.files) 项")
                            }
                        }
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    ViewThatFits(in: .horizontal) {
                        if selectable && !selected {
                            Text("\(diskSize(group.selectedBytes)) / \(diskSize(group.available))")
                        }
                        Text(diskSize(selectable ? group.available : group.total))
                    }
                    .font(.system(size: 13, weight: .medium))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                }
                .monospacedDigit().lineLimit(1)
                .padding(.trailing, 14)
                .frame(height: 56)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(group.id.groupName)
            .accessibilityValue(selectable
                ? "已选 \(group.selectedFiles) 项，共 \(diskSize(group.available)) 可选"
                : "仅查看，\(diskSize(group.total))")
            .accessibilityHint("查看分类明细")
        }
        .buttonStyle(.plain)
        .background(.white.opacity(hovered ? 0.115 : 0.065), in: RoundedRectangle(cornerRadius: 12))
        .onHover { hovered = $0 }
        .disabled(!model.canEdit)
    }
}
