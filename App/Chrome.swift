import CoreGraphics
import SwiftUI

// MARK: - Teenage Engineering "CV-01" Industrial Hardware Design System
// Inspired by OP-1 Field, TP-7, EP-133 K.O. II & Dieter Rams / Braun:
// Bead-blasted anodized aluminum chassis, flush all-glass black OLED windows,
// tactile physical keycaps with real press travel, recessed Torx fasteners,
// perforated speaker grilles, and semantic Field color coding.

enum TE {
    // Anodized Bead-Blasted Aluminum Chassis Tones (Warm Industrial Silver-Grey)
    static let chassisTop = Color(red: 0.906, green: 0.904, blue: 0.892)      // #E7E6E3
    static let chassisBottom = Color(red: 0.858, green: 0.855, blue: 0.842)   // #DBD9D6
    static let panelWell = Color(red: 0.818, green: 0.815, blue: 0.802)       // Recessed aluminum tray
    static let keycapTop = Color(red: 0.955, green: 0.953, blue: 0.944)       // Clean matte off-white keycap
    static let keycapBottom = Color(red: 0.895, green: 0.892, blue: 0.880)
    static let keycapDarkTop = Color(red: 0.215, green: 0.220, blue: 0.230)   // Charcoal keycap
    static let keycapDarkBottom = Color(red: 0.145, green: 0.148, blue: 0.156)

    // Flush All-Glass Black OLED Display Tones
    static let oledBg = Color(red: 0.055, green: 0.058, blue: 0.064)          // #0E0F10
    static let oledDeep = Color(red: 0.035, green: 0.037, blue: 0.042)
    static let oledInk = Color(red: 0.945, green: 0.950, blue: 0.935)
    static let oledDim = Color(red: 0.56, green: 0.58, blue: 0.57)
    static let oledMuted = Color(red: 0.34, green: 0.36, blue: 0.37)

    // Silkscreen Ink on Anodized Aluminum
    static let ink = Color(red: 0.115, green: 0.120, blue: 0.128)             // Deep charcoal silkscreen
    static let inkSecondary = Color(red: 0.36, green: 0.37, blue: 0.38)
    static let inkMuted = Color(red: 0.52, green: 0.53, blue: 0.52)
    static let seam = Color.black.opacity(0.11)
    static let highlight = Color.white.opacity(0.75)

    // Signature Teenage Engineering Field Semantic Palette (OP-1 Field encoders)
    static let orange = Color(red: 0.965, green: 0.310, blue: 0.095)          // #F64F18 TE Signal Orange
    static let orangeDark = Color(red: 0.810, green: 0.225, blue: 0.055)
    static let blue = Color(red: 0.165, green: 0.425, blue: 0.855)            // #2A6CDA Field Blue
    static let ochre = Color(red: 0.865, green: 0.615, blue: 0.145)           // #DD9D25 Field Ochre
    static let sage = Color(red: 0.245, green: 0.645, blue: 0.475)            // #3FA579 Field Green
    static let ledGreen = Color(red: 0.18, green: 0.84, blue: 0.46)
    static let ledRed = Color(red: 0.95, green: 0.25, blue: 0.22)
    static let slate = Color(red: 0.36, green: 0.38, blue: 0.41)

    static let radiusLarge: CGFloat = 14
    static let radiusMedium: CGFloat = 10
    static let radiusKey: CGFloat = 8
}

// MARK: - Pre-baked Subtle Bead-Blasted Aluminum Micro-Grain Texture

private final class AluminumGrainBank: @unchecked Sendable {
    static let shared = AluminumGrainBank()
    let tile: CGImage?

    private init() {
        let size = 128
        var state: UInt64 = 0xA10A_B1A5_7E01_4221
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        for i in 0..<(size * size) {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            let v = UInt8((z ^ (z >> 31)) & 0xFF)
            let base = i * 4
            pixels[base + 0] = v
            pixels[base + 1] = v
            pixels[base + 2] = v
            pixels[base + 3] = 255
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        if let provider = CGDataProvider(data: Data(pixels) as CFData) {
            tile = CGImage(
                width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: size * 4, space: cs,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
            )
        } else {
            tile = nil
        }
    }
}

// MARK: - Anodized Aluminum Chassis Surface (Full-Window Hardware Body)

struct AnodizedChassisBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [TE.chassisTop, TE.chassisBottom],
                startPoint: .top,
                endPoint: .bottom
            )

            // Fine machined bead-blasted aluminum grain (barely perceptible tactile realism)
            if let img = AluminumGrainBank.shared.tile {
                Image(decorative: img, scale: 2.0)
                    .resizable(resizingMode: .tile)
                    .blendMode(.overlay)
                    .opacity(0.055)
            }

            // Subtle overhead studio light falloff across top aluminum bezel
            LinearGradient(
                colors: [Color.white.opacity(0.45), .clear, Color.black.opacity(0.05)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

// MARK: - Hardware Micro-Details: CNC Hex Screw, Braun Speaker Grille, Physical LED

struct MachinedScrew: View {
    var diameter: CGFloat = 10
    var rotation: Double = 22

    var body: some View {
        ZStack {
            // Recessed counterbore shadow
            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color.black.opacity(0.28), Color.white.opacity(0.65)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: diameter + 1.5, height: diameter + 1.5)

            // Brushed steel screw head
            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color(white: 0.86), Color(white: 0.68)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: diameter, height: diameter)
                .overlay(Circle().strokeBorder(Color.black.opacity(0.22), lineWidth: 0.6))

            // Recessed hex/slot socket
            Canvas { context, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                let r = size.width * 0.26
                var hex = Path()
                for i in 0..<6 {
                    let a = Double(i) * (.pi / 3.0) + rotation * .pi / 180.0
                    let pt = CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r)
                    if i == 0 { hex.move(to: pt) } else { hex.addLine(to: pt) }
                }
                hex.closeSubpath()
                context.fill(hex, with: .color(Color.black.opacity(0.42)))
            }
            .frame(width: diameter, height: diameter)
        }
        .accessibilityHidden(true)
    }
}

/// Iconic Braun / Teenage Engineering perforated speaker dot matrix
struct SpeakerGrilleDots: View {
    var columns: Int = 7
    var rows: Int = 3
    var dotSize: CGFloat = 2.6
    var spacing: CGFloat = 4.2

    var body: some View {
        VStack(spacing: spacing) {
            ForEach(0..<rows, id: \.self) { _ in
                HStack(spacing: spacing) {
                    ForEach(0..<columns, id: \.self) { _ in
                        Circle()
                            .fill(Color.black.opacity(0.42))
                            .frame(width: dotSize, height: dotSize)
                            .overlay(
                                Circle()
                                    .stroke(Color.white.opacity(0.55), lineWidth: 0.4)
                                    .offset(y: 0.5)
                            )
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Physical recessed LED jewel (lit = warm diode glow, off = dark recessed lens)
struct HardwareLED: View {
    let isOn: Bool
    var color: Color = TE.orange
    var size: CGFloat = 6.5

    var body: some View {
        ZStack {
            if isOn {
                Circle()
                    .fill(color.opacity(0.45))
                    .frame(width: size * 2.1, height: size * 2.1)
                    .blur(radius: 3)
            }
            Circle()
                .fill(
                    isOn
                        ? RadialGradient(
                            colors: [.white.opacity(0.92), color, color.opacity(0.85)],
                            center: UnitPoint(x: 0.35, y: 0.32),
                            startRadius: 0.5,
                            endRadius: size * 0.65
                        )
                        : RadialGradient(
                            colors: [Color(white: 0.34), Color(white: 0.18)],
                            center: UnitPoint(x: 0.35, y: 0.32),
                            startRadius: 0.5,
                            endRadius: size * 0.65
                        )
                )
                .frame(width: size, height: size)
                .overlay(Circle().strokeBorder(Color.black.opacity(0.32), lineWidth: 0.6))
        }
    }
}

// MARK: - Flush All-Glass Black OLED Window (OP-1 Field / TP-7 Screen Housing)

struct FlushOLEDWindow<Content: View>: View {
    var padding: CGFloat = 16
    var radius: CGFloat = 11
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [TE.oledBg, TE.oledDeep],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    // Subtle top-left flush glass glare
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.065), .clear, .clear],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .allowsHitTesting(false)
                }
            )
            .overlay(
                // Recessed CNC glass bezel lip
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.85), lineWidth: 1.2)
            )
            .background(
                RoundedRectangle(cornerRadius: radius + 1.5, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.black.opacity(0.24), Color.white.opacity(0.75)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .padding(-1.5)
            )
            .environment(\.colorScheme, .dark)
    }
}

// MARK: - Machined Aluminum Tray Card & Recessed Well

struct HardwareCard<Content: View>: View {
    var padding: CGFloat = 14
    var radius: CGFloat = TE.radiusMedium
    var recessed: Bool = false
    var active: Bool = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(
                        recessed
                            ? LinearGradient(colors: [Color(red: 0.80, green: 0.798, blue: 0.785), Color(red: 0.835, green: 0.832, blue: 0.820)],
                                             startPoint: .top, endPoint: .bottom)
                            : LinearGradient(colors: [TE.keycapTop, TE.keycapBottom],
                                             startPoint: .top, endPoint: .bottom)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        active ? TE.orange.opacity(0.85) : Color.black.opacity(recessed ? 0.14 : 0.12),
                        lineWidth: active ? 1.35 : 0.9
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius - 0.8, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(recessed ? 0.0 : 0.85), .clear],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.9
                    )
                    .padding(0.8)
                    .allowsHitTesting(false)
            )
            .shadow(color: recessed ? .clear : Color.black.opacity(0.11), radius: 3.5, y: 2)
    }
}

// MARK: - Tactile Physical Keycap Buttons (Signal Orange / Matte White / Charcoal)

struct TactileKeyButtonStyle: ButtonStyle {
    enum Tone { case orange, white, charcoal, danger }
    var tone: Tone = .white
    var compact: Bool = false
    var minWidth: CGFloat? = nil
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let height: CGFloat = compact ? 32 : 42
        let radius: CGFloat = compact ? 8 : 10

        let (topColor, bottomColor, sideColor, textColor): (Color, Color, Color, Color) = {
            switch tone {
            case .orange:
                return (
                    hovered ? Color(red: 1.00, green: 0.36, blue: 0.13) : TE.orange,
                    TE.orangeDark,
                    Color(red: 0.62, green: 0.15, blue: 0.03),
                    .white
                )
            case .danger:
                return (
                    hovered ? Color(red: 0.96, green: 0.28, blue: 0.24) : TE.ledRed,
                    Color(red: 0.74, green: 0.15, blue: 0.14),
                    Color(red: 0.52, green: 0.10, blue: 0.09),
                    .white
                )
            case .charcoal:
                return (
                    hovered ? Color(red: 0.25, green: 0.255, blue: 0.265) : TE.keycapDarkTop,
                    TE.keycapDarkBottom,
                    Color(red: 0.07, green: 0.072, blue: 0.08),
                    .white.opacity(0.94)
                )
            case .white:
                return (
                    hovered ? Color(red: 0.985, green: 0.983, blue: 0.976) : TE.keycapTop,
                    TE.keycapBottom,
                    Color(red: 0.68, green: 0.675, blue: 0.662),
                    TE.ink
                )
            }
        }()

        configuration.label
            .font(.system(size: compact ? 12 : 13.5, weight: .semibold))
            .foregroundStyle(textColor)
            .padding(.horizontal, compact ? 13 : 18)
            .frame(minWidth: minWidth)
            .frame(height: height)
            .background {
                ZStack {
                    // 3D physical keycap sidewall skirt
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(sideColor)
                        .offset(y: pressed ? 0.5 : 2.5)

                    // Keycap top surface
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(LinearGradient(colors: [topColor, bottomColor], startPoint: .top, endPoint: .bottom))
                        .overlay(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .strokeBorder(Color.black.opacity(0.22), lineWidth: 0.85)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: radius - 1, style: .continuous)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [Color.white.opacity(tone == .white ? 0.9 : 0.32), .clear],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.9
                                )
                                .padding(0.8)
                        )
                }
            }
            .offset(y: pressed ? 2.0 : 0)
            .shadow(color: Color.black.opacity(pressed ? 0.08 : 0.18), radius: pressed ? 1 : 4, y: pressed ? 0.5 : 3)
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .opacity(enabled ? 1 : 0.42)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: pressed)
            .onHover { hovered = $0 }
    }
}

struct HardwareIconKeyStyle: ButtonStyle {
    var size: CGFloat = 32
    var dark: Bool = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(dark ? Color.white.opacity(0.9) : TE.ink.opacity(hovered ? 1 : 0.78))
            .frame(width: size, height: size)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(dark ? Color.black.opacity(0.6) : Color(red: 0.68, green: 0.675, blue: 0.662))
                        .offset(y: pressed ? 0.4 : 2.0)
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: dark
                                    ? [TE.keycapDarkTop, TE.keycapDarkBottom]
                                    : [hovered ? Color(white: 0.98) : TE.keycapTop, TE.keycapBottom],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.black.opacity(0.20), lineWidth: 0.8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(LinearGradient(colors: [Color.white.opacity(dark ? 0.18 : 0.85), .clear], startPoint: .top, endPoint: .bottom), lineWidth: 0.8)
                                .padding(0.8)
                        )
                }
            }
            .offset(y: pressed ? 1.5 : 0)
            .shadow(color: Color.black.opacity(pressed ? 0.06 : 0.14), radius: pressed ? 1 : 2.5, y: pressed ? 0.5 : 1.5)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(enabled ? 1 : 0.38)
            .onHover { hovered = $0 }
    }
}

// MARK: - Mechanical Segmented Rocker Bar (EP-133 / OP-1 Field Style)

struct MechanicalSegmentedControl<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: Option?

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.self) { option in
                let selected = selection == option
                Button {
                    selection = option
                } label: {
                    HStack(spacing: 5) {
                        if selected {
                            HardwareLED(isOn: true, color: TE.orange, size: 5)
                        }
                        Text(label(option))
                            .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? .white : TE.ink.opacity(hovered == option ? 0.95 : 0.72))
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            .fill(
                                selected
                                    ? LinearGradient(colors: [TE.keycapDarkTop, TE.keycapDarkBottom], startPoint: .top, endPoint: .bottom)
                                    : LinearGradient(colors: [hovered == option ? TE.keycapTop : .clear, hovered == option ? TE.keycapBottom : .clear], startPoint: .top, endPoint: .bottom)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            .strokeBorder(selected ? Color.black.opacity(0.45) : .clear, lineWidth: 0.8)
                    )
                    .shadow(color: selected ? Color.black.opacity(0.22) : .clear, radius: 2, y: 1)
                    .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hovered = option } else if hovered == option { hovered = nil }
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(TE.panelWell, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.black.opacity(0.14), lineWidth: 0.9)
        )
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selection)
    }
}

// MARK: - Recessed Search Slot

struct HardwareSearchField: View {
    let placeholder: String
    @Binding var text: String
    var onClear: (() -> Void)? = nil
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(focused ? TE.orange : TE.inkMuted)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(TE.ink)
                .focused($focused)
            if !text.isEmpty {
                Button {
                    if let onClear { onClear() } else { text = "" }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(TE.inkMuted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Color(red: 0.96, green: 0.96, blue: 0.95), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(focused ? TE.orange.opacity(0.8) : Color.black.opacity(0.16), lineWidth: focused ? 1.2 : 0.9)
        )
        .shadow(color: Color.white.opacity(0.65), radius: 0, y: 1)
    }
}

// MARK: - Segmented LCD Meter Bar (OP-1 / EP-133 Style)

struct LCDMeterBar: View {
    struct Segment: Identifiable {
        let id: String
        let ratio: Double
        let color: Color
    }

    let segments: [Segment]
    var cells: Int = 24
    var height: CGFloat = 7
    var spacing: CGFloat = 2
    var onDarkOLED: Bool = true
    var highlightedID: String? = nil

    init(fraction: Double, tint: Color = TE.orange, cells: Int = 22, height: CGFloat = 6, spacing: CGFloat = 2, onDarkOLED: Bool = true) {
        let clamped = min(1, max(0, fraction))
        self.segments = clamped > 0 ? [Segment(id: "fill", ratio: clamped, color: tint)] : []
        self.cells = cells
        self.height = height
        self.spacing = spacing
        self.onDarkOLED = onDarkOLED
    }

    init(segments: [Segment], cells: Int = 28, height: CGFloat = 7, spacing: CGFloat = 2, onDarkOLED: Bool = true, highlightedID: String? = nil) {
        self.segments = segments
        self.cells = cells
        self.height = height
        self.spacing = spacing
        self.onDarkOLED = onDarkOLED
        self.highlightedID = highlightedID
    }

    var body: some View {
        let resolved = resolveCells()
        HStack(spacing: spacing) {
            ForEach(0..<cells, id: \.self) { index in
                let cell = resolved[index]
                let active = cell != nil
                let isFocused = highlightedID == nil || cell?.id == highlightedID
                let offColor = onDarkOLED ? Color.white.opacity(0.11) : Color.black.opacity(0.10)
                let color = cell?.color ?? offColor
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(active ? color.opacity(isFocused ? 1.0 : 0.25) : offColor)
                    .frame(height: height)
            }
        }
        .animation(.easeOut(duration: 0.16), value: highlightedID)
    }

    private func resolveCells() -> [(id: String, color: Color)?] {
        var result = Array<(id: String, color: Color)?>(repeating: nil, count: cells)
        var cursor = 0
        for seg in segments where seg.ratio > 0 && cursor < cells {
            let count = max(1, Int((seg.ratio * Double(cells)).rounded()))
            let end = min(cells, cursor + count)
            for i in cursor..<end {
                result[i] = (seg.id, seg.color)
            }
            cursor = end
        }
        return result
    }
}

// MARK: - OP-1 Field Vector OLED Oscilloscope + Physical Rocker Switch + Tags

struct VectorOscilloscope: View {
    let samples: [Double]
    var color: Color = TE.orange

    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            // Classic OP-1 dotted vector coordinate grid
            for row in 1...2 {
                let y = h * CGFloat(row) / 3.0
                var g = Path()
                g.move(to: CGPoint(x: 0, y: y)); g.addLine(to: CGPoint(x: w, y: y))
                context.stroke(g, with: .color(.white.opacity(0.12)), style: StrokeStyle(lineWidth: 0.7, dash: [2, 4]))
            }
            for col in 1...4 {
                let x = w * CGFloat(col) / 5.0
                var v = Path()
                v.move(to: CGPoint(x: x, y: 0)); v.addLine(to: CGPoint(x: x, y: h))
                context.stroke(v, with: .color(.white.opacity(0.06)), style: StrokeStyle(lineWidth: 0.6, dash: [2, 4]))
            }
            guard samples.count >= 2 else { return }
            let step = w / CGFloat(samples.count - 1)
            var path = Path()
            var fillPath = Path()
            for (idx, val) in samples.enumerated() {
                let x = CGFloat(idx) * step
                let y = h - CGFloat(min(1, max(0.08, val))) * (h - 6) - 3
                if idx == 0 {
                    path.move(to: CGPoint(x: x, y: y))
                    fillPath.move(to: CGPoint(x: x, y: h))
                    fillPath.addLine(to: CGPoint(x: x, y: y))
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                    fillPath.addLine(to: CGPoint(x: x, y: y))
                }
            }
            fillPath.addLine(to: CGPoint(x: w, y: h))
            fillPath.closeSubpath()

            // Subtle phosphor under-fill
            context.fill(
                fillPath,
                with: .linearGradient(
                    Gradient(colors: [color.opacity(0.24), color.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: h)
                )
            )
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
            if let last = samples.last {
                let y = h - CGFloat(min(1, max(0.08, last))) * (h - 6) - 3
                context.fill(Path(ellipseIn: CGRect(x: w - 5, y: y - 5, width: 10, height: 10)), with: .color(color.opacity(0.42)))
                context.fill(Path(ellipseIn: CGRect(x: w - 2.5, y: y - 2.5, width: 5, height: 5)), with: .color(.white))
            }
        }
    }
}

struct PhysicalRockerSwitch: View {
    let isOn: Bool
    var disabled: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            // Recessed switch well with authentic Dieter Rams I / O legends
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isOn ? TE.orange : Color(red: 0.72, green: 0.715, blue: 0.70))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.black.opacity(0.24), lineWidth: 0.9))
                .overlay {
                    HStack {
                        Text("I")
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(isOn ? 0.9 : 0.0))
                            .padding(.leading, 6)
                        Spacer()
                        Text("O")
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color.black.opacity(isOn ? 0.0 : 0.42))
                            .padding(.trailing, 5.5)
                    }
                }
                .frame(width: 40, height: 22)

            // Machined switch slider block with tactile grip ribs
            HStack {
                if isOn { Spacer(minLength: 0) }
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.97), Color(white: 0.85)], startPoint: .top, endPoint: .bottom))
                    .overlay(RoundedRectangle(cornerRadius: 4.5, style: .continuous).strokeBorder(Color.black.opacity(0.22), lineWidth: 0.7))
                    .overlay {
                        HStack(spacing: 2) {
                            Rectangle().fill(Color.black.opacity(0.18)).frame(width: 1, height: 8)
                            Rectangle().fill(Color.black.opacity(0.18)).frame(width: 1, height: 8)
                        }
                    }
                    .frame(width: 18, height: 17)
                    .shadow(color: .black.opacity(0.22), radius: 1.5, y: 1)
                if !isOn { Spacer(minLength: 0) }
            }
            .padding(2.5)
            .frame(width: 40, height: 22)
        }
        .opacity(disabled ? 0.42 : 1)
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.72), value: isOn)
    }
}

struct HardwareCheckbox: View {
    enum Mark { case unchecked, partial, checked }
    let mark: Mark
    var disabled: Bool = false

    var body: some View {
        let active = mark != .unchecked
        ZStack {
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .fill(active ? TE.orange : Color(red: 0.96, green: 0.96, blue: 0.95))
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .strokeBorder(active ? TE.orangeDark : Color.black.opacity(0.28), lineWidth: 1)
            if mark == .checked {
                Image(systemName: "checkmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white)
            } else if mark == .partial {
                RoundedRectangle(cornerRadius: 1)
                    .fill(.white)
                    .frame(width: 8, height: 2)
            }
        }
        .frame(width: 17, height: 17)
        .opacity(disabled ? 0.4 : 1)
    }
}

struct SilkscreenBadge: View {
    let text: String
    var tint: Color = TE.ink
    var filled: Bool = false
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: 3.5) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 9, weight: .bold))
            }
            Text(text)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
        }
        .foregroundStyle(filled ? .white : tint)
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2.5)
        .background(
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .fill(filled ? tint : tint.opacity(0.11))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .strokeBorder(filled ? .clear : tint.opacity(0.24), lineWidth: 0.8)
        )
    }
}

struct HardwareSeam: View {
    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.black.opacity(0.12)).frame(height: 1)
            Rectangle().fill(Color.white.opacity(0.60)).frame(height: 1)
        }
    }
}
