import CleanupKit
import SwiftUI

struct SmartScanResults: View {
    let model: ReviewModel
    let showDetails: () -> Void
    @Environment(Workspace.self) private var workspace
    private var hasChoices: Bool { model.groups.contains { $0.eligibleFiles > 0 } }

    var body: some View {
        let actionable = model.groups.filter { $0.eligibleFiles > 0 }
        let readOnly = model.groups.filter { $0.eligibleFiles == 0 }

        VStack(alignment: .leading, spacing: 14) {
            header
            if model.groups.isEmpty {
                FlushOLEDWindow(padding: 20, radius: 11) {
                    VStack(spacing: 6) {
                        Text("NO TARGETS FOUND")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(TE.oledDim)
                        Text("没有找到匹配的项目")
                            .font(.system(size: 12.5))
                            .foregroundStyle(TE.oledMuted)
                    }
                    .frame(maxWidth: .infinity, minHeight: 84)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(actionable) { group in
                            ResultCategory(group: group, model: model)
                        }
                        if !readOnly.isEmpty {
                            if !actionable.isEmpty {
                                HStack(spacing: 8) {
                                    Text("READ-ONLY · 只读保护")
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .foregroundStyle(TE.inkMuted)
                                    Rectangle().fill(Color.black.opacity(0.10)).frame(height: 1)
                                }
                                .padding(.top, 6)
                                .padding(.bottom, 1)
                                .padding(.horizontal, 4)
                            }
                            ForEach(readOnly) { group in
                                ResultCategory(group: group, model: model)
                            }
                        }
                    }
                    .padding(5)
                }
                .background(TE.panelWell, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.black.opacity(0.14), lineWidth: 0.9))
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: CGFloat(model.groups.count) * 64 + (readOnly.isEmpty ? 12 : 34))
            }
            if hasChoices {
                footer
            } else {
                Button("更改扫描范围") { workspace.panel = .scanScope }
                    .buttonStyle(TactileKeyButtonStyle(tone: .orange))
                    .frame(maxWidth: .infinity)
                    .disabled(workspace.busy)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    HardwareLED(isOn: true, color: TE.ledGreen, size: 7)
                    Text("扫描完成")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(TE.ink)
                }
                Spacer()
                Button("重新扫描", systemImage: "arrow.clockwise") { model.requestRescan(workspace) }
                    .buttonStyle(TactileKeyButtonStyle(tone: .white, compact: true))
                    .disabled(workspace.busy || !model.canEdit)
                    .help("重新扫描 ⌘R")
                Button("返回首页", systemImage: "xmark") { model.invalidate() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(HardwareIconKeyStyle(size: 30))
                    .help("关闭本次结果，返回首页")
                    .disabled(!model.canEdit)
            }

            HStack(spacing: 10) {
                let partial = model.pulse?.partial == true
                if hasChoices {
                    Text("可选 \(diskSize(model.groups.reduce(0) { $0 + $1.available }))")
                        .foregroundStyle(TE.inkSecondary)
                        .monospacedDigit()
                }
                Button {
                    showDetails()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: partial ? "exclamationmark.triangle.fill" : "info.circle")
                        Text(partial ? "部分可读" : "扫描详情")
                    }
                    .foregroundStyle(partial ? TE.orange : TE.inkSecondary)
                }
                .buttonStyle(.plain)
                Spacer()
                if hasChoices {
                    Button {
                        workspace.panel = .scanScope
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "slider.horizontal.3")
                            Text("扫描范围")
                        }
                        .foregroundStyle(TE.inkSecondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(workspace.busy || !model.canEdit)
                }
            }
            .font(.system(size: 11.5, weight: .medium))
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            // Compact recessed OLED counter readout
            FlushOLEDWindow(padding: 10, radius: 9) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(diskSize(model.total.bytes))
                        .font(.system(size: 19, weight: .bold, design: .monospaced))
                        .foregroundStyle(model.total.bytes > 0 ? TE.orange : TE.oledDim)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(.snappy(duration: 0.2), value: model.total.bytes)
                    HStack(spacing: 6) {
                        Button {
                            model.review()
                        } label: {
                            HStack(spacing: 2) {
                                Text("已选 \(model.total.count) 项")
                                Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .bold))
                            }
                            .foregroundStyle(model.total.count == 0 ? TE.oledMuted : TE.oledInk)
                        }
                        .help("检查所选项")
                        .disabled(model.total.count == 0)

                        Spacer(minLength: 4)

                        Button("推荐") { model.resetSelection(suggested: true) }
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color(white: 0.86))
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6))
                            .help("仅选建议项")

                        Button("全不选") { model.resetSelection(suggested: false) }
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color(white: 0.82).opacity(model.total.count == 0 ? 0.35 : 1))
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(model.total.count == 0 ? 0.04 : 0.11), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.white.opacity(model.total.count == 0 ? 0.06 : 0.14), lineWidth: 0.6))
                            .disabled(model.total.count == 0)
                    }
                    .font(.system(size: 11))
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .lineLimit(1).minimumScaleFactor(0.85)

            MoveSelectionButton(model: model)
                .buttonStyle(TactileKeyButtonStyle(tone: .orange, minWidth: 124))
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
    private var mark: HardwareCheckbox.Mark {
        if selected { return .checked }
        return group.selectedFiles > 0 ? .partial : .unchecked
    }
    private var selectedRatio: Double {
        guard selectable, group.available > 0 else { return 0 }
        return min(1, Double(group.selectedBytes) / Double(group.available))
    }

    var body: some View {
        HStack(spacing: 0) {
            if selectable {
                Button {
                    model.toggleCategory(group.id, !selected)
                } label: {
                    HardwareCheckbox(mark: mark)
                        .frame(width: 42, height: 48)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel((selected ? "取消选择" : "全选") + group.id.groupName)
                .accessibilityValue("已选 \(group.selectedFiles) 项，共 \(group.eligibleFiles) 项可选")
            } else {
                Image(systemName: "lock.fill")
                    .font(.system(size: 11.5))
                    .frame(width: 42)
                    .foregroundStyle(TE.inkMuted)
                    .accessibilityHidden(true)
            }

            Button {
                model.openGroup(group)
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 6) {
                            Text(group.id.groupName)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(selectable ? TE.ink : TE.inkSecondary)
                            if !selectable {
                                SilkscreenBadge(text: "LOCKED", tint: TE.inkMuted)
                            }
                        }
                        Group {
                            if selectable {
                                Text("已选 \(group.selectedFiles) / \(group.eligibleFiles) 项")
                            } else {
                                Text("\(group.files) 项 · 保持原样")
                            }
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(TE.inkSecondary)
                    }
                    Spacer(minLength: 0)
                    ViewThatFits(in: .horizontal) {
                        if selectable && !selected && group.selectedBytes > 0 {
                            Text("\(diskSize(group.selectedBytes)) / \(diskSize(group.available))")
                        }
                        Text(diskSize(selectable ? group.available : group.total))
                    }
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(selectable ? TE.ink : TE.inkSecondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(hovered ? TE.orange : TE.inkMuted)
                }
                .monospacedDigit().lineLimit(1)
                .padding(.trailing, 12)
                .frame(height: 52)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(group.id.groupName)
            .accessibilityValue(selectable
                ? "已选 \(group.selectedFiles) 项，共 \(diskSize(group.available)) 可选"
                : "仅查看，\(diskSize(group.total))")
            .accessibilityHint("查看分类明细")
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(
                    selectable
                        ? LinearGradient(
                            colors: [hovered ? Color(white: 0.985) : TE.keycapTop, TE.keycapBottom],
                            startPoint: .top, endPoint: .bottom
                        )
                        : LinearGradient(
                            colors: [Color(red: 0.855, green: 0.852, blue: 0.840), Color(red: 0.835, green: 0.832, blue: 0.820)],
                            startPoint: .top, endPoint: .bottom
                        )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    group.selectedFiles > 0 ? TE.orange.opacity(0.65) : Color.black.opacity(hovered ? 0.22 : 0.12),
                    lineWidth: group.selectedFiles > 0 ? 1.15 : 0.85
                )
        )
        .overlay(alignment: .bottomLeading) {
            if selectedRatio > 0 {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(TE.orange)
                        .frame(width: max(8, proxy.size.width * selectedRatio), height: 2.2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .allowsHitTesting(false)
            }
        }
        .shadow(color: selectable ? Color.black.opacity(0.08) : .clear, radius: 2, y: 1)
        .onHover { hovered = $0 }
        .disabled(!model.canEdit)
    }
}
