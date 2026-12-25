import CleanupKit
import SwiftUI

struct DiskPlatter: View {
    let usage: Double?
    let surface: DiskSurface?
    let scanning: Bool
    let showingResults: Bool
    private static let empty = DiskSurface(capacity: 1, available: 1, profile: nil)
    let openScope: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover: CGPoint?
    @State private var introDone = false

    private var percentage: String {
        usage?.formatted(.percent.precision(.fractionLength(0))) ?? "—"
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size.width
            let hit = hover.flatMap { surface?.hit($0, size: size) }
            let separated = !scanning && (showingResults || introDone || reduceMotion)
            let focus = separated ? hit.flatMap { surface?.sectors[$0] } : nil
            let dimmed = focus?.kind == .available ? 0.12 : (focus?.kind == .unclassified ? 0.22 : 0.36)
            let disk = surface ?? Self.empty
            let value = focus.map { diskSize($0.bytes) } ?? percentage
            ZStack {
                ForEach(disk.sectors, id: \.kind) { sector in
                    let selected = sector.kind == focus?.kind
                    SectorLayer(sector: sector, separation: separated ? 1 : 0)
                        .animation(separated && !reduceMotion ? .smooth(duration: 0.34) : nil, value: separated)
                        .scaleEffect(selected ? 1.045 : 1, anchor: sector.zoomAnchor)
                        .opacity(focus == nil || selected ? 1 : dimmed)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: focus?.kind)
                        .zIndex(selected ? 1 : 0)
                }
                if !reduceMotion && !separated && (scanning || surface != nil) {
                    ScanSweep(disk: disk, repeating: scanning)
                        .id(scanning)
                        .allowsHitTesting(false)
                        .task {
                            if scanning {
                                introDone = true
                                return
                            }
                            do { try await Task.sleep(for: .seconds(ScanTrail.duration)) } catch { return }
                            introDone = true
                        }
                }

                VStack(spacing: focus == nil ? 1 : 4) {
                    Text(value)
                        .font(.system(size: size * (focus == nil ? 0.071 : 0.052), weight: .medium, design: .rounded))
                        .monospacedDigit().tracking(focus == nil ? -0.7 : -0.4)
                    Text(focus?.kind.title ?? "已用")
                        .font(.system(size: max(10, size * 0.031), weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: size * 0.26)
                .allowsHitTesting(false)
                .zIndex(2)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .onTapGesture {
                guard !scanning else { return }
                hover = nil
                openScope()
            }
            .onContinuousHover { phase in
                if case let .active(location) = phase {
                    if hover == nil || surface?.hit(location, size: size) != hit { hover = location }
                } else {
                    hover = nil
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(focus?.kind.title ?? "磁盘已用空间")
            .accessibilityValue(value)
            .accessibilityHint(scanning ? "" : "打开扫描范围")
            .accessibilityAddTraits(scanning ? .isImage : .isButton)
            .accessibilityAction { if !scanning { openScope() } }
        }
    }
}

private extension DiskSurface.Kind {
    var title: String {
        switch self {
        case .files(.users): "用户文件"
        case .files(.applications): "应用"
        case .files(.system): "系统"
        case .files(.library): "资源库"
        case .files(.other): "其他文件"
        case .unclassified: "其他已用"
        case .available: "可用空间"
        case .used: "已用空间"
        }
    }
}

private struct SectorLayer: View, Animatable {
    let sector: DiskSurface.Sector
    var separation: Double
    private static let margin = 2.0
    nonisolated var animatableData: Double {
        get { separation }
        set { separation = newValue }
    }

    var body: some View {
        Canvas { graphics, bounds in
            graphics.withCGContext { context in
                let scale = (bounds.width - 2 * Self.margin) / DiskSurface.diameter
                context.translateBy(x: bounds.width / 2, y: bounds.height / 2)
                context.scaleBy(x: scale, y: scale)
                for pixel in sector.pixels {
                    let shift = pixel.offset
                    context.setFillColor(pixel.color)
                    context.addPath(pixel.path.offsetBy(dx: shift.width * separation,
                                                        dy: shift.height * separation).cgPath)
                    context.fillPath()
                }
            }
        }
        .padding(-Self.margin)
    }
}

// The stationary grayscale layer stays cached. Only cells within the wake
// need a color pass, and the timeline goes away as soon as the sweep ends.
private struct ScanSweep: View {
    let disk: DiskSurface
    let repeating: Bool
    @State private var start = Date.now

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60)) { clock in
            let trail = ScanTrail(elapsed: clock.date.timeIntervalSince(start), repeating: repeating)
            Canvas { graphics, bounds in
                graphics.withCGContext { context in
                    let scale = bounds.width / DiskSurface.diameter
                    context.translateBy(x: bounds.width / 2, y: bounds.height / 2)
                    context.scaleBy(x: scale, y: scale)
                    for sector in disk.sectors {
                        for pixel in sector.pixels {
                            guard let color = trail.color(at: pixel.position) else { continue }
                            context.setAlpha(0.55 + 0.45 * Double(pixel.level) / 255)
                            context.setFillColor(color)
                            context.addPath(pixel.path.cgPath)
                            context.fillPath()
                        }
                    }
                }
            }
        }
    }
}
