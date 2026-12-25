import CleanupKit
import SwiftUI

/// Skeuomorphic CNC Machined-Aluminum Mechanical Hard Drive Platter Bay (Teenage Engineering CV-01):
/// - Bead-blasted CNC aluminum deck housing with 4 corner Torx fasteners, laser-etched 60-tick radial scale & SEEK/RDY LED
/// - Mirror-polished anisotropic cobalt-titanium HDD platter with fine optical diffraction grooves,
///   magnetic block texture, and Teenage Engineering Field color sector rim bands
/// - Motorized platter spin during active scanning + CNC 6-bolt turned spindle clamp with flush circular black OLED hub
/// - Photorealistic CNC Voice-Coil Actuator Assembly: dark neodymium VCM magnet yoke, copper coil counterweight tail,
///   curved amber-copper FPC flex ribbon cable, skeletonized aluminum arm, cast platter shadow, and Signal-Orange R/W head
struct DiskPlatter: View {
    let usage: Double?
    let surface: DiskSurface?
    let scanning: Bool
    let showingResults: Bool
    @Binding var externalFocus: DiskSurface.Kind?
    private static let empty = DiskSurface(capacity: 1, available: 1, profile: nil)
    let openScope: () -> Void
    var openAnalysis: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover: CGPoint?
    @State private var scanStart = Date.now

    init(
        usage: Double?,
        surface: DiskSurface?,
        scanning: Bool,
        showingResults: Bool,
        externalFocus: Binding<DiskSurface.Kind?> = .constant(nil),
        openScope: @escaping () -> Void,
        openAnalysis: (() -> Void)? = nil
    ) {
        self.usage = usage
        self.surface = surface
        self.scanning = scanning
        self.showingResults = showingResults
        self._externalFocus = externalFocus
        self.openScope = openScope
        self.openAnalysis = openAnalysis
    }

    private var percentage: String {
        usage?.formatted(.percent.precision(.fractionLength(0))) ?? "—"
    }

    private func isAnalyzable(_ kind: DiskSurface.Kind?) -> Bool {
        guard openAnalysis != nil, case .files = kind else { return false }
        return true
    }

    var body: some View {
        let disk = surface ?? Self.empty

        GeometryReader { geometry in
            let box = min(geometry.size.width, geometry.size.height)
            let platterSize = box * 0.765
            let center = CGPoint(x: box * 0.465, y: box * 0.485)
            let platterRadius = platterSize * 0.5
            let hubRadius = platterRadius * (DiskSurface.inner / DiskSurface.outer)

            // Convert hover coordinates relative to the platter center
            let localHover: CGPoint? = hover.map { pt in
                CGPoint(x: pt.x - (center.x - platterRadius), y: pt.y - (center.y - platterRadius))
            }
            let hit = (!scanning ? localHover.flatMap { surface?.hit($0, size: platterSize) } : nil)
            let hoveredSector = hit.flatMap { surface?.sectors[$0] }
            let externalSector = (hoveredSector == nil && !scanning)
                ? externalFocus.flatMap { kind in surface?.sectors.first(where: { $0.kind == kind }) }
                : nil
            let focus = hoveredSector ?? externalSector
            let value = focus.map { diskSize($0.bytes) } ?? percentage

            // Target actuator arm sweep (0.0 = parked cleanly on outer track/ramp, 1.0 = inner data track)
            let targetArmSeek: Double = {
                if let f = focus {
                    return 0.24 + (1.0 - Double(f.rect.midY)) * 0.66
                }
                return 0.0
            }()

            TimelineView(.animation(minimumInterval: 1 / 60, paused: !scanning || reduceMotion)) { clock in
                let elapsed = (scanning && !reduceMotion) ? clock.date.timeIntervalSince(scanStart) : 0.0
                let spinDeg: Double = scanning ? (elapsed * 240.0).truncatingRemainder(dividingBy: 360.0) : 0.0
                let liveSeek: Double = scanning
                    ? (0.50 + 0.34 * sin(elapsed * 8.2) + 0.16 * cos(elapsed * 21.0))
                    : targetArmSeek
                let headLEDOn = scanning || focus != nil

                ZStack {
                    // 1. Machined Bead-Blasted Aluminum HDD Deck Housing
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.882, green: 0.879, blue: 0.868), Color(red: 0.822, green: 0.819, blue: 0.806)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .strokeBorder(Color.black.opacity(0.17), lineWidth: 1)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 19, style: .continuous)
                                .strokeBorder(
                                    LinearGradient(colors: [Color.white.opacity(0.88), .clear], startPoint: .top, endPoint: .bottom),
                                    lineWidth: 1
                                )
                                .padding(1)
                        )
                        .shadow(color: Color.black.opacity(0.13), radius: 12, y: 5)

                    // Laser-etched 60-tick radial precision degree scale on the anodized deck bezel
                    Canvas { context, size in
                        let c = center
                        let innerTickR = platterRadius + 12.5
                        for i in 0..<60 {
                            let angle = Double(i) * (.pi * 2.0 / 60.0) - .pi / 2
                            // Skip ticks behind the bottom-right VCM actuator housing
                            let deg = Double(i) * 6.0
                            if deg > 112 && deg < 164 { continue }
                            let isCardinal = i.isMultiple(of: 15)
                            let isMajor = i.isMultiple(of: 5)
                            let len: CGFloat = isCardinal ? 6.5 : (isMajor ? 4.5 : 2.5)
                            let p0 = CGPoint(x: c.x + cos(angle) * innerTickR, y: c.y + sin(angle) * innerTickR)
                            let p1 = CGPoint(x: c.x + cos(angle) * (innerTickR + len), y: c.y + sin(angle) * (innerTickR + len))
                            var tick = Path()
                            tick.move(to: p0); tick.addLine(to: p1)
                            context.stroke(
                                tick,
                                with: .color(isCardinal ? TE.orange.opacity(0.75) : Color.black.opacity(isMajor ? 0.28 : 0.14)),
                                lineWidth: isCardinal ? 1.2 : 0.75
                            )
                        }
                    }
                    .allowsHitTesting(false)

                    // Corner CNC Torx Fasteners + Silkscreen Telemetry
                    VStack {
                        HStack {
                            MachinedScrew(diameter: 10, rotation: 15)
                            Text("HDD-01")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(TE.inkMuted)
                                .padding(.leading, 4)
                            Spacer()
                            HStack(spacing: 5) {
                                HardwareLED(isOn: scanning, color: TE.orange, size: 5.5)
                                Text(scanning ? "SEEK" : "RDY")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(scanning ? TE.orange : TE.inkMuted)
                            }
                            .padding(.trailing, 4)
                            MachinedScrew(diameter: 10, rotation: 48)
                        }
                        Spacer()
                        HStack {
                            MachinedScrew(diameter: 10, rotation: 33)
                            Text("7200 RPM · APFS")
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .foregroundStyle(TE.inkMuted)
                                .padding(.leading, 4)
                            Spacer()
                            MachinedScrew(diameter: 10, rotation: 72)
                        }
                    }
                    .padding(13)
                    .allowsHitTesting(false)

                    // 2. Deep Recessed Cast-Metal Platter Cavity Well + Machined Step Lip
                    ZStack {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [Color(red: 0.13, green: 0.135, blue: 0.145), Color(red: 0.06, green: 0.064, blue: 0.072)],
                                    center: .center,
                                    startRadius: platterRadius * 0.5,
                                    endRadius: platterRadius + 10
                                )
                            )
                            .frame(width: platterSize + 19, height: platterSize + 19)
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        LinearGradient(
                                            colors: [Color.black.opacity(0.55), Color.white.opacity(0.82)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ),
                                        lineWidth: 2
                                    )
                            )

                        // Inner milled metallic shadow step inside cavity
                        Circle()
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                            .frame(width: platterSize + 10, height: platterSize + 10)
                    }
                    .position(center)
                    .allowsHitTesting(false)

                    // 3. Mirror-Polished Anisotropic Cobalt-Titanium HDD Platter + Etched Data Tracks
                    ZStack {
                        // Outer precision diamond-cut chamfer rim
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [Color(white: 0.98), Color(white: 0.62), Color(white: 0.94)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: platterSize, height: platterSize)
                            .shadow(color: Color.black.opacity(0.62), radius: 9, y: 4)

                        // Photorealistic Anisotropic Brushed Mirror-Chrome Bowtie Reflection
                        Circle()
                            .fill(
                                AngularGradient(
                                    gradient: Gradient(stops: [
                                        .init(color: Color(red: 0.68, green: 0.70, blue: 0.73), location: 0.00),
                                        .init(color: Color(red: 0.98, green: 0.985, blue: 0.995), location: 0.11),
                                        .init(color: Color(red: 0.55, green: 0.57, blue: 0.60), location: 0.24),
                                        .init(color: Color(red: 0.93, green: 0.94, blue: 0.955), location: 0.37),
                                        .init(color: Color(red: 0.72, green: 0.74, blue: 0.77), location: 0.50),
                                        .init(color: Color(red: 0.99, green: 0.992, blue: 1.00), location: 0.62),
                                        .init(color: Color(red: 0.53, green: 0.55, blue: 0.58), location: 0.75),
                                        .init(color: Color(red: 0.92, green: 0.93, blue: 0.945), location: 0.88),
                                        .init(color: Color(red: 0.68, green: 0.70, blue: 0.73), location: 1.00),
                                    ]),
                                    center: .center,
                                    angle: .degrees(spinDeg * 0.18 - 38)
                                )
                            )
                            .frame(width: platterSize - 4, height: platterSize - 4)

                        // Subtle radial overhead depth falloff on the metal disc
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [Color.black.opacity(0.10), .clear, Color.white.opacity(0.12)],
                                    center: .center,
                                    startRadius: hubRadius,
                                    endRadius: platterRadius
                                )
                            )
                            .frame(width: platterSize - 4, height: platterSize - 4)

                        // Precision laser-etched magnetic data tracks, sector blocks & Field rim bands
                        Canvas { context, canvasSize in
                            let c = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                            let outerR = (min(canvasSize.width, canvasSize.height) - 6) * 0.5
                            let innerR = outerR * (DiskSurface.inner / DiskSurface.outer)
                            drawEtchedPlatterSurface(
                                context: &context,
                                center: c,
                                innerR: innerR,
                                outerR: outerR,
                                disk: disk,
                                focus: focus,
                                spinRadians: spinDeg * .pi / 180.0,
                                scanning: scanning
                            )
                        }
                        .frame(width: platterSize, height: platterSize)

                        // Razor-sharp outer beveled chrome lip highlight
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.96), Color.black.opacity(0.32), Color.white.opacity(0.75)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1.5
                            )
                            .frame(width: platterSize - 1.5, height: platterSize - 1.5)
                    }
                    .position(center)
                    .allowsHitTesting(false)

                    // 4. Machined 6-Bolt Turned Spindle Motor Clamp + Flush Circular Black OLED Hub
                    ZStack {
                        SpindleClampRing(diameter: hubRadius * 2.20, rotationDeg: spinDeg)

                        let oledD = hubRadius * 1.56
                        Circle()
                            .fill(LinearGradient(colors: [TE.oledBg, TE.oledDeep], startPoint: .top, endPoint: .bottom))
                            .frame(width: oledD, height: oledD)
                            .overlay(
                                Circle()
                                    .fill(
                                        LinearGradient(
                                            colors: [Color.white.opacity(0.11), .clear, .clear],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                            )
                            .overlay(Circle().strokeBorder(Color.black.opacity(0.92), lineWidth: 1.5))

                        VStack(spacing: focus == nil ? 1.5 : 2.5) {
                            Text(value)
                                .font(.system(size: oledD * (focus == nil ? 0.27 : 0.20), weight: .semibold, design: .monospaced))
                                .foregroundStyle(focus != nil ? focus!.kind.fieldColor : TE.oledInk)
                                .monospacedDigit()
                            Text(focus?.kind.title ?? "已用")
                                .font(.system(size: max(9.5, oledD * 0.115), weight: .medium))
                                .foregroundStyle(TE.oledDim)
                            if isAnalyzable(focus?.kind) {
                                Text("点击分析")
                                    .font(.system(size: max(8.5, oledD * 0.09), weight: .semibold))
                                    .foregroundStyle(TE.orange)
                            }
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(width: oledD * 0.80)
                    }
                    .position(center)
                    .allowsHitTesting(false)

                    // 5. Photorealistic VCM Actuator Assembly (Magnet Yoke + Copper FPC + Skeletonized Arm + Orange Head)
                    MechanicalActuatorArm(
                        boxSize: box,
                        seekFraction: liveSeek,
                        activeLED: headLEDOn
                    )
                    .animation(scanning ? .linear(duration: 0.08) : (reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.74)), value: liveSeek)
                    .allowsHitTesting(false)
                }
            }
            .frame(width: box, height: box)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !scanning else { return }
                let targetKind = focus?.kind
                hover = nil
                if isAnalyzable(targetKind), let openAnalysis {
                    openAnalysis()
                } else {
                    openScope()
                }
            }
            .onContinuousHover { phase in
                if case let .active(location) = phase {
                    hover = location
                    let pt = CGPoint(x: location.x - (center.x - platterRadius), y: location.y - (center.y - platterRadius))
                    let newHit = !scanning ? surface?.hit(pt, size: platterSize) : nil
                    let newKind = newHit.flatMap { surface?.sectors[$0].kind }
                    if externalFocus != newKind { externalFocus = newKind }
                } else {
                    hover = nil
                    if externalFocus != nil { externalFocus = nil }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(focus?.kind.title ?? "磁盘已用空间")
            .accessibilityValue(value)
            .accessibilityHint(scanning ? "" : "打开扫描范围")
            .accessibilityAddTraits(scanning ? .isImage : .isButton)
            .accessibilityAction { if !scanning { openScope() } }
        }
        .onChange(of: scanning) { _, isNowScanning in
            if isNowScanning { scanStart = Date.now }
        }
    }

    // MARK: - Precision Platter Etching Canvas

    private func drawEtchedPlatterSurface(
        context: inout GraphicsContext,
        center: CGPoint,
        innerR: CGFloat,
        outerR: CGFloat,
        disk: DiskSurface,
        focus: DiskSurface.Sector?,
        spinRadians: Double,
        scanning: Bool
    ) {
        let span = outerR * outerR - innerR * innerR

        // 1. Ultra-fine concentric servo diffraction grooves across the entire mirror platter
        let grooveCount = 34
        for i in 1..<grooveCount {
            let frac = CGFloat(i) / CGFloat(grooveCount)
            let r = innerR + (outerR - innerR) * frac
            let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            let isMajor = i.isMultiple(of: 6)
            context.stroke(
                Path(ellipseIn: rect),
                with: .color(Color.black.opacity(isMajor ? 0.13 : 0.055)),
                lineWidth: isMajor ? 0.8 : 0.55
            )
            if isMajor {
                context.stroke(
                    Path(ellipseIn: rect.insetBy(dx: -0.7, dy: -0.7)),
                    with: .color(Color.white.opacity(0.28)),
                    lineWidth: 0.5
                )
            }
        }

        // 2. Real Disk Sectors — etched magnetic track contrast + vivid TE Field calibration rim bands
        for sector in disk.sectors {
            let isAvailable = sector.kind == .available
            let isSelected = focus?.kind == sector.kind
            let isDimmed = focus != nil && !isSelected

            let r0 = sqrt(innerR * innerR + sector.rect.minY * span)
            let r1 = sqrt(innerR * innerR + sector.rect.maxY * span)
            let a0 = sector.rect.minX * .pi * 2 - .pi / 2 + (scanning ? spinRadians * 0.16 : 0)
            let a1 = sector.rect.maxX * .pi * 2 - .pi / 2 + (scanning ? spinRadians * 0.16 : 0)

            var wedge = Path()
            wedge.addArc(center: center, radius: r1 - 1.5, startAngle: .radians(a0), endAngle: .radians(a1), clockwise: false)
            wedge.addArc(center: center, radius: r0 + 1.5, startAngle: .radians(a1), endAngle: .radians(a0), clockwise: true)
            wedge.closeSubpath()

            if !isAvailable {
                let accent = sector.kind.fieldColor
                // Authentic burned-disc / magnetic written-zone darkening (keeps metallic luster crystal clear!)
                let magneticDarkAlpha = isSelected ? 0.18 : (isDimmed ? 0.04 : 0.11)
                context.fill(wedge, with: .color(Color(red: 0.08, green: 0.10, blue: 0.13).opacity(magneticDarkAlpha)))

                // Subtle Field color wash (stronger when hovered so the selected sector clearly lights up)
                let colorTintAlpha = isSelected ? 0.24 : (isDimmed ? 0.03 : 0.075)
                context.fill(wedge, with: .color(accent.opacity(colorTintAlpha)))

                // High-density precision engraved data track arcs inside occupied sectors
                let trackSteps = max(4, Int((r1 - r0) / 4.2))
                for t in 1..<trackSteps {
                    let tr = r0 + (r1 - r0) * CGFloat(t) / CGFloat(trackSteps)
                    var arc = Path()
                    arc.addArc(center: center, radius: tr, startAngle: .radians(a0 + 0.012), endAngle: .radians(a1 - 0.012), clockwise: false)
                    let isAccentRing = t.isMultiple(of: 5)
                    context.stroke(
                        arc,
                        with: .color(
                            isAccentRing
                                ? accent.opacity(isSelected ? 0.55 : (isDimmed ? 0.10 : 0.28))
                                : Color.black.opacity(isSelected ? 0.16 : 0.10)
                        ),
                        lineWidth: isAccentRing ? 0.9 : 0.6
                    )
                }

                // Signature Teenage Engineering Field color rim indicator band on outer edge of sector
                let bandR = r1 - 4.2
                var band = Path()
                band.addArc(center: center, radius: bandR, startAngle: .radians(a0 + 0.008), endAngle: .radians(a1 - 0.008), clockwise: false)
                context.stroke(
                    band,
                    with: .color(accent.opacity(isSelected ? 1.0 : (isDimmed ? 0.25 : 0.94))),
                    style: StrokeStyle(lineWidth: isSelected ? 5.2 : 3.8, lineCap: .butt)
                )

                // Crisp inner-track reference hairline
                var innerArc = Path()
                innerArc.addArc(center: center, radius: r0 + 3.2, startAngle: .radians(a0 + 0.012), endAngle: .radians(a1 - 0.012), clockwise: false)
                context.stroke(
                    innerArc,
                    with: .color(accent.opacity(isSelected ? 0.72 : (isDimmed ? 0.12 : 0.42))),
                    lineWidth: 1.1
                )
            } else if isSelected {
                context.fill(wedge, with: .color(Color.white.opacity(0.22)))
            }

            // Razor-sharp laser-etched radial seam between sectors
            context.stroke(wedge, with: .color(Color.black.opacity(isSelected ? 0.45 : 0.22)), lineWidth: isSelected ? 1.1 : 0.75)
        }

        // 3. Rotating physical optical timing index mark on platter rim (makes spin tangibly readable!)
        let idxAngle = spinRadians - .pi / 2
        var idxMark = Path()
        idxMark.move(to: CGPoint(x: center.x + cos(idxAngle) * (outerR - 10), y: center.y + sin(idxAngle) * (outerR - 10)))
        idxMark.addLine(to: CGPoint(x: center.x + cos(idxAngle) * (outerR - 2), y: center.y + sin(idxAngle) * (outerR - 2)))
        context.stroke(idxMark, with: .color(TE.orange), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
    }
}

// MARK: - Machined 6-Bolt Turned Spindle Motor Clamp (Rotates with Platter)

private struct SpindleClampRing: View {
    let diameter: CGFloat
    let rotationDeg: Double

    var body: some View {
        ZStack {
            // Turned steel spindle clamp collar with anisotropic sheen
            Circle()
                .fill(
                    AngularGradient(
                        colors: [Color(white: 0.78), Color(white: 0.95), Color(white: 0.66), Color(white: 0.92), Color(white: 0.78)],
                        center: .center,
                        angle: .degrees(rotationDeg * 0.25 - 20)
                    )
                )
                .frame(width: diameter, height: diameter)
                .overlay(Circle().strokeBorder(Color.black.opacity(0.36), lineWidth: 1.1))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.55), lineWidth: 0.7).padding(1.2))
                .shadow(color: Color.black.opacity(0.38), radius: 6, y: 3)

            // Machined inner chamfer groove around the OLED window
            Circle()
                .strokeBorder(Color.black.opacity(0.22), lineWidth: 0.8)
                .frame(width: diameter * 0.76, height: diameter * 0.76)

            // 6 precision hex bolts rotating with the platter spindle
            ForEach(0..<6, id: \.self) { i in
                let angle = (Double(i) * 60.0 + rotationDeg) * .pi / 180.0
                let r = diameter * 0.434
                let boltD = max(4.8, diameter * 0.068)
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.48), Color(white: 0.88)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: boltD, height: boltD)
                    .overlay(Circle().fill(Color.black.opacity(0.55)).frame(width: boltD * 0.44, height: boltD * 0.44))
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.42), lineWidth: 0.5))
                    .offset(x: cos(angle) * r, y: sin(angle) * r)
            }
        }
    }
}

// MARK: - Photorealistic CNC Mechanical Read/Write Actuator Arm + VCM Yoke + Copper FPC Ribbon

private struct MechanicalActuatorArm: View {
    let boxSize: CGFloat
    let seekFraction: Double // 0 = parked on outer track, 1 = inner tracks near spindle
    let activeLED: Bool

    var body: some View {
        let pivot = CGPoint(x: boxSize * 0.822, y: boxSize * 0.820)
        let armLength = boxSize * 0.378
        // Clean swing arc: parked neatly near outer track (-114°), seeking inward to -148° without covering OLED hub
        let swingDeg = -114.0 - seekFraction * 34.0

        ZStack {
            // 1. Curved Copper Flex-Circuit Ribbon (FPC) looping from chassis bay to actuator arm
            Canvas { context, _ in
                var ribbon = Path()
                ribbon.move(to: CGPoint(x: pivot.x - boxSize * 0.075, y: pivot.y + boxSize * 0.045))
                ribbon.addCurve(
                    to: CGPoint(x: pivot.x - boxSize * 0.045, y: pivot.y - boxSize * 0.095),
                    control1: CGPoint(x: pivot.x - boxSize * 0.14, y: pivot.y + boxSize * 0.02),
                    control2: CGPoint(x: pivot.x - boxSize * 0.13, y: pivot.y - boxSize * 0.07)
                )
                context.stroke(ribbon, with: .color(Color.black.opacity(0.28)), style: StrokeStyle(lineWidth: 6.5, lineCap: .round))
                context.stroke(ribbon, with: .color(Color(red: 0.78, green: 0.43, blue: 0.14)), style: StrokeStyle(lineWidth: 4.8, lineCap: .round))
                context.stroke(ribbon, with: .color(Color(red: 0.94, green: 0.68, blue: 0.32).opacity(0.85)), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
            }

            // 2. Sculpted Dark Neodymium VCM (Voice Coil Motor) Magnet Yoke tucked behind pivot
            Canvas { context, _ in
                var yoke = Path()
                let rx = pivot.x + boxSize * 0.015
                let ry = pivot.y + boxSize * 0.015
                yoke.addArc(center: pivot, radius: boxSize * 0.102, startAngle: .degrees(-12), endAngle: .degrees(102), clockwise: false)
                yoke.addArc(center: pivot, radius: boxSize * 0.048, startAngle: .degrees(102), endAngle: .degrees(-12), clockwise: true)
                yoke.closeSubpath()
                context.fill(
                    yoke,
                    with: .linearGradient(
                        Gradient(colors: [Color(white: 0.26), Color(white: 0.14)]),
                        startPoint: CGPoint(x: pivot.x, y: pivot.y),
                        endPoint: CGPoint(x: rx + 26, y: ry + 26)
                    )
                )
                context.stroke(yoke, with: .color(Color.black.opacity(0.65)), lineWidth: 1.0)
                context.stroke(yoke, with: .color(Color.white.opacity(0.18)), lineWidth: 0.6)
            }
            .shadow(color: .black.opacity(0.24), radius: 3, y: 2)

            // 3. Soft Cast Shadow beneath the hovering CNC arm onto the mirror platter
            armAssembly(length: armLength, shadowOnly: true)
                .position(x: pivot.x + 2, y: pivot.y + 6)
                .rotationEffect(.degrees(swingDeg), anchor: UnitPoint(x: (pivot.x + 2) / max(1, boxSize), y: (pivot.y + 6) / max(1, boxSize)))
                .blur(radius: 3.5)
                .opacity(0.26)

            // 4. Machined Aluminum Skeletonized Actuator Arm + Copper Counterweight + Orange R/W Slider
            armAssembly(length: armLength, shadowOnly: false)
                .position(pivot)
                .rotationEffect(.degrees(swingDeg), anchor: UnitPoint(x: pivot.x / max(1, boxSize), y: pivot.y / max(1, boxSize)))

            // 5. CNC Precision Pivot Bearing Assembly
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.90), Color(white: 0.60)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: boxSize * 0.122, height: boxSize * 0.122)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.38), lineWidth: 1))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.65), lineWidth: 0.7).padding(1))
                    .shadow(color: .black.opacity(0.32), radius: 5, y: 2.5)

                Circle()
                    .fill(Color(white: 0.20))
                    .frame(width: boxSize * 0.068, height: boxSize * 0.068)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6))

                MachinedScrew(diameter: max(9, boxSize * 0.044), rotation: 18)
            }
            .position(pivot)
        }
        .frame(width: boxSize, height: boxSize)
    }

    private func armAssembly(length: CGFloat, shadowOnly: Bool) -> some View {
        Canvas { context, size in
            let ox = size.width / 2
            let oy = size.height / 2

            // Rear copper voice-coil counterweight fork extending slightly behind pivot
            if !shadowOnly {
                var coil = Path()
                coil.move(to: CGPoint(x: ox - 24, y: oy - 11))
                coil.addLine(to: CGPoint(x: ox - 6, y: oy - 13))
                coil.addLine(to: CGPoint(x: ox - 6, y: oy + 13))
                coil.addLine(to: CGPoint(x: ox - 24, y: oy + 11))
                coil.closeSubpath()
                context.fill(coil, with: .color(Color(red: 0.74, green: 0.41, blue: 0.16)))
                context.stroke(coil, with: .color(Color.black.opacity(0.45)), lineWidth: 0.8)
            }

            // Primary CNC machined aluminum E-block actuator arm
            var body = Path()
            body.move(to: CGPoint(x: ox - 10, y: oy - 13.5))
            body.addLine(to: CGPoint(x: ox + length * 0.68, y: oy - 5.4))
            body.addLine(to: CGPoint(x: ox + length * 0.88, y: oy - 3.0))
            body.addLine(to: CGPoint(x: ox + length, y: oy - 2.0))
            body.addLine(to: CGPoint(x: ox + length, y: oy + 2.0))
            body.addLine(to: CGPoint(x: ox + length * 0.88, y: oy + 3.0))
            body.addLine(to: CGPoint(x: ox + length * 0.68, y: oy + 5.4))
            body.addLine(to: CGPoint(x: ox - 10, y: oy + 13.5))
            body.closeSubpath()

            if shadowOnly {
                context.fill(body, with: .color(.black))
                return
            }

            context.fill(
                body,
                with: .linearGradient(
                    Gradient(colors: [Color(white: 0.96), Color(white: 0.80), Color(white: 0.66)]),
                    startPoint: CGPoint(x: ox, y: oy - 14),
                    endPoint: CGPoint(x: ox, y: oy + 14)
                )
            )
            context.stroke(body, with: .color(Color.black.opacity(0.38)), lineWidth: 0.95)

            // Precision top chamfer highlight along upper spine of arm
            var ridge = Path()
            ridge.move(to: CGPoint(x: ox + 4, y: oy - 11.2))
            ridge.addLine(to: CGPoint(x: ox + length * 0.68, y: oy - 4.4))
            context.stroke(ridge, with: .color(Color.white.opacity(0.75)), lineWidth: 0.8)

            // Skeletonized CNC weight-reduction triangular cutout (authentic HDD engineering!)
            var cutout = Path()
            cutout.move(to: CGPoint(x: ox + length * 0.22, y: oy - 5.2))
            cutout.addLine(to: CGPoint(x: ox + length * 0.56, y: oy - 2.4))
            cutout.addLine(to: CGPoint(x: ox + length * 0.56, y: oy + 2.4))
            cutout.addLine(to: CGPoint(x: ox + length * 0.22, y: oy + 5.2))
            cutout.closeSubpath()
            context.fill(cutout, with: .color(Color(white: 0.16).opacity(0.72)))
            context.stroke(cutout, with: .color(Color.white.opacity(0.48)), lineWidth: 0.65)

            // Secondary micro gimbal flexure eyelet near tip
            let eyelet = CGRect(x: ox + length * 0.66, y: oy - 2.2, width: 4.4, height: 4.4)
            context.fill(Path(ellipseIn: eyelet), with: .color(Color(white: 0.22)))
            context.stroke(Path(ellipseIn: eyelet), with: .color(Color.white.opacity(0.45)), lineWidth: 0.5)

            // Teenage Engineering Signal-Orange Read/Write Magnetic Slider Head at the tip
            let tipRect = CGRect(x: ox + length - 12.5, y: oy - 3.8, width: 13.5, height: 7.6)
            context.fill(Path(roundedRect: tipRect, cornerRadius: 2.2), with: .color(TE.orange))
            context.stroke(Path(roundedRect: tipRect, cornerRadius: 2.2), with: .color(TE.orangeDark), lineWidth: 0.85)
            // Specular gleam across top edge of slider
            var tipHighlight = Path()
            tipHighlight.move(to: CGPoint(x: tipRect.minX + 2, y: tipRect.minY + 1.2))
            tipHighlight.addLine(to: CGPoint(x: tipRect.maxX - 2, y: tipRect.minY + 1.2))
            context.stroke(tipHighlight, with: .color(Color.white.opacity(0.48)), lineWidth: 0.8)

            // Active laser-precision read/write gleam at magnetic slider tip when seeking or hovering a track
            if activeLED {
                let glowRect = CGRect(x: ox + length - 5, y: oy - 5.5, width: 11, height: 11)
                context.fill(Path(ellipseIn: glowRect), with: .color(TE.orange.opacity(0.65)))
                let dotRect = CGRect(x: ox + length - 1.5, y: oy - 2, width: 4, height: 4)
                context.fill(Path(ellipseIn: dotRect), with: .color(.white))
            }
        }
        .frame(width: length * 2.4, height: 54)
    }
}

// MARK: - Sector Field Palette Semantics

extension DiskSurface.Kind {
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

    /// Teenage Engineering OP-1 Field inspired semantic color encoding
    var fieldColor: Color {
        switch self {
        case .files(.users): TE.orange
        case .files(.applications): TE.blue
        case .files(.library): TE.ochre
        case .files(.system): TE.slate
        case .files(.other): TE.sage
        case .unclassified: Color(red: 0.50, green: 0.52, blue: 0.54)
        case .available: Color(red: 0.76, green: 0.77, blue: 0.78)
        case .used: TE.orange
        }
    }
}
