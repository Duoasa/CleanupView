import SwiftUI

/// Transparent badges use one 160-point coordinate space. The cropped badges
/// in the result tiles and the full miniatures in the rail share the geometry.
struct CareIcon: View {
    let module: CareModule

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let scale = side / 160
            guard scale > 0 else { return }
            context.translateBy(x: (size.width - side) / 2, y: (size.height - side) / 2)
            context.scaleBy(x: scale, y: scale)
            plate(in: &context, scale: scale)
            emblem(in: &context, scale: scale)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private struct Tint {
        let light: UInt32
        let body: UInt32
        let foot: UInt32
        let glass: UInt32
        let relief: UInt32
    }

    private var tint: Tint {
        switch module {
        case .cleanup:
            Tint(light: 0xd3f895, body: 0x679740, foot: 0x243d12, glass: 0xb9ff8b, relief: 0xb3cf9f)
        case .protection:
            Tint(light: 0xfeb5ee, body: 0xa64689, foot: 0x49103e, glass: 0xff94f8, relief: 0xd696ce)
        case .performance:
            Tint(light: 0xffdb87, body: 0xb15b29, foot: 0x53210d, glass: 0xffc25d, relief: 0xffbd8d)
        case .applications:
            Tint(light: 0x90dffc, body: 0x3055be, foot: 0x11127f, glass: 0x6ebcff, relief: 0x80aff0)
        case .clutter:
            Tint(light: 0xa1f7eb, body: 0x458d92, foot: 0x113d42, glass: 0x81ffe5, relief: 0x80c7de)
        }
    }

    private func color(_ rgb: UInt32, alpha: Double = 1) -> Color {
        Color(.sRGB, red: Double(rgb >> 16) / 255,
              green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255, opacity: alpha)
    }

    private var outline: Path {
        switch module {
        case .cleanup:
            return Path(ellipseIn: CGRect(x: 2, y: 4, width: 156, height: 143))
        case .protection:
            return Path { p in
                p.move(to: CGPoint(x: 59, y: 5))
                p.addLine(to: CGPoint(x: 111, y: 5))
                p.addQuadCurve(to: CGPoint(x: 123, y: 11), control: CGPoint(x: 119, y: 5))
                p.addLine(to: CGPoint(x: 152, y: 53))
                p.addQuadCurve(to: CGPoint(x: 155, y: 66), control: CGPoint(x: 156, y: 58))
                p.addLine(to: CGPoint(x: 148, y: 96))
                p.addQuadCurve(to: CGPoint(x: 142, y: 109), control: CGPoint(x: 147, y: 103))
                p.addLine(to: CGPoint(x: 113, y: 140))
                p.addQuadCurve(to: CGPoint(x: 98, y: 146), control: CGPoint(x: 107, y: 146))
                p.addLine(to: CGPoint(x: 51, y: 146))
                p.addQuadCurve(to: CGPoint(x: 37, y: 139), control: CGPoint(x: 43, y: 146))
                p.addLine(to: CGPoint(x: 6, y: 105))
                p.addQuadCurve(to: CGPoint(x: 3, y: 91), control: CGPoint(x: 1, y: 100))
                p.addLine(to: CGPoint(x: 11, y: 50))
                p.addQuadCurve(to: CGPoint(x: 17, y: 38), control: CGPoint(x: 12, y: 44))
                p.addLine(to: CGPoint(x: 46, y: 10))
                p.addQuadCurve(to: CGPoint(x: 59, y: 5), control: CGPoint(x: 51, y: 5))
                p.closeSubpath()
            }
        case .performance:
            return Path { p in
                p.move(to: CGPoint(x: 41, y: 6))
                p.addLine(to: CGPoint(x: 128, y: 6))
                p.addQuadCurve(to: CGPoint(x: 144, y: 24), control: CGPoint(x: 143, y: 6))
                p.addLine(to: CGPoint(x: 157, y: 137))
                p.addCurve(to: CGPoint(x: 145, y: 145), control1: CGPoint(x: 159, y: 149), control2: CGPoint(x: 151, y: 148))
                p.addLine(to: CGPoint(x: 88, y: 117))
                p.addQuadCurve(to: CGPoint(x: 76, y: 117), control: CGPoint(x: 82, y: 114))
                p.addLine(to: CGPoint(x: 13, y: 145))
                p.addQuadCurve(to: CGPoint(x: 3, y: 136), control: CGPoint(x: 1, y: 150))
                p.addLine(to: CGPoint(x: 16, y: 34))
                p.addQuadCurve(to: CGPoint(x: 41, y: 6), control: CGPoint(x: 18, y: 6))
                p.closeSubpath()
            }
        case .applications:
            return Path { p in
                p.move(to: CGPoint(x: 70, y: 7))
                p.addQuadCurve(to: CGPoint(x: 95, y: 6), control: CGPoint(x: 82, y: 0))
                p.addLine(to: CGPoint(x: 140, y: 30))
                p.addQuadCurve(to: CGPoint(x: 150, y: 48), control: CGPoint(x: 149, y: 35))
                p.addLine(to: CGPoint(x: 157, y: 92))
                p.addQuadCurve(to: CGPoint(x: 146, y: 115), control: CGPoint(x: 159, y: 105))
                p.addLine(to: CGPoint(x: 98, y: 143))
                p.addQuadCurve(to: CGPoint(x: 67, y: 143), control: CGPoint(x: 82, y: 152))
                p.addLine(to: CGPoint(x: 14, y: 112))
                p.addQuadCurve(to: CGPoint(x: 3, y: 89), control: CGPoint(x: 1, y: 104))
                p.addLine(to: CGPoint(x: 11, y: 49))
                p.addQuadCurve(to: CGPoint(x: 23, y: 31), control: CGPoint(x: 13, y: 37))
                p.closeSubpath()
            }
        case .clutter:
            return Path { p in
                p.move(to: CGPoint(x: 81, y: 15))
                p.addCurve(to: CGPoint(x: 146, y: 56), control1: CGPoint(x: 134, y: -8), control2: CGPoint(x: 158, y: 12))
                p.addCurve(to: CGPoint(x: 156, y: 110), control1: CGPoint(x: 140, y: 74), control2: CGPoint(x: 153, y: 81))
                p.addCurve(to: CGPoint(x: 102, y: 139), control1: CGPoint(x: 160, y: 146), control2: CGPoint(x: 137, y: 158))
                p.addCurve(to: CGPoint(x: 62, y: 139), control1: CGPoint(x: 85, y: 130), control2: CGPoint(x: 79, y: 130))
                p.addCurve(to: CGPoint(x: 4, y: 107), control1: CGPoint(x: 22, y: 158), control2: CGPoint(x: -4, y: 142))
                p.addCurve(to: CGPoint(x: 14, y: 52), control1: CGPoint(x: 10, y: 82), control2: CGPoint(x: 24, y: 79))
                p.addCurve(to: CGPoint(x: 81, y: 15), control1: CGPoint(x: 4, y: 15), control2: CGPoint(x: 23, y: -6))
                p.closeSubpath()
            }
        }
    }

    private func plate(in c: inout GraphicsContext, scale: CGFloat) {
        let path = outline
        let t = tint
        let top = CGPoint(x: 78, y: 2)
        let base = CGPoint(x: 68, y: 149)
        let edge = path.offsetBy(dx: 0, dy: 6)
        if scale > 0.22 {
            var shadow = c
            shadow.addFilter(.blur(radius: 3 * scale))
            shadow.fill(edge.offsetBy(dx: 0, dy: 1), with: .color(.black.opacity(0.34)))
        }
        c.fill(edge, with: .linearGradient(Gradient(colors: [
            color(t.glass), color(t.foot), color(0x0a041a), color(t.foot)
        ]), startPoint: CGPoint(x: 1, y: 75), endPoint: CGPoint(x: 130, y: 122)))
        c.stroke(edge, with: .color(color(t.glass, alpha: 0.31)), lineWidth: 0.8)
        c.fill(path, with: .linearGradient(Gradient(stops: [
            .init(color: color(t.light), location: 0),
            .init(color: color(t.body), location: 0.40),
            .init(color: color(t.foot), location: 0.93)
        ]), startPoint: top, endPoint: base))

        var rim = c
        rim.clip(to: path)
        rim.fill(path, with: .radialGradient(Gradient(colors: [
            color(t.light, alpha: 0.84), color(t.glass, alpha: 0.19), .clear
        ]), center: CGPoint(x: 100, y: 29), startRadius: 6, endRadius: 95))
        rim.stroke(path, with: .linearGradient(Gradient(colors: [
            .white.opacity(0.7), .white.opacity(0.09), .black.opacity(0.30), .white.opacity(0.20)
        ]), startPoint: top, endPoint: base), lineWidth: 4.4)
        if scale > 0.22 {
            var light = rim
            light.addFilter(.blur(radius: 2.5 * scale))
            light.stroke(path, with: .linearGradient(Gradient(colors: [
                .white.opacity(0.60), .clear, .black.opacity(0.18)
            ]), startPoint: CGPoint(x: 2, y: 27), endPoint: CGPoint(x: 57, y: 71)), lineWidth: 12)
            rim.fill(path, with: .linearGradient(Gradient(stops: [
                .init(color: .white.opacity(0.21), location: 0),
                .init(color: .white.opacity(0.06), location: 0.38),
                .init(color: .clear, location: 0.41)
            ]), startPoint: .zero, endPoint: CGPoint(x: 130, y: 106)))
            rim.stroke(path, with: .color(.white.opacity(0.21)), lineWidth: 1.2)
        }
    }

    private func emblem(in c: inout GraphicsContext, scale: CGFloat) {
        let small = scale < 0.22
        let t = tint
        let path = symbol
        let bounds = path.boundingRect
        let a = CGPoint(x: bounds.midX, y: bounds.minY)
        let b = CGPoint(x: bounds.midX, y: bounds.maxY)
        if !small {
            var shadow = c
            shadow.addFilter(.blur(radius: 4.5 * scale))
            shadow.fill(path.offsetBy(dx: 0.6, dy: 7.8), with: .color(.black.opacity(0.33)))
        }
        c.fill(path.offsetBy(dx: -0.4, dy: 2.4), with: .linearGradient(
            Gradient(colors: [color(t.relief), color(t.body)]), startPoint: a, endPoint: b))
        c.fill(path, with: .linearGradient(Gradient(colors: [
            .white, color(0xf2f0fa), small ? .white : color(t.relief)
        ]), startPoint: a, endPoint: b))
        c.stroke(path, with: .linearGradient(Gradient(colors: [
            .white.opacity(0.78), .white.opacity(0.05), .black.opacity(0.11)
        ]), startPoint: a, endPoint: b), lineWidth: 1.0)
        if module == .cleanup {
            let button = Path(ellipseIn: CGRect(x: 72, y: 48, width: 18, height: 15))
            let slot = Path(roundedRect: CGRect(x: 72, y: 86, width: 18, height: 7), cornerRadius: 3.5)
            for feature in [button, slot] {
                c.fill(feature.offsetBy(dx: 0, dy: 1.3), with: .color(.white.opacity(0.74)))
                c.fill(feature, with: .linearGradient(Gradient(colors: [
                    color(0x588044), color(0xbedc9d)
                ]), startPoint: CGPoint(x: 80, y: feature.boundingRect.minY),
                                       endPoint: CGPoint(x: 80, y: feature.boundingRect.maxY)))
            }
        } else if module == .clutter {
            let lip = Path(roundedRect: CGRect(x: 94, y: 83, width: 18, height: 6), cornerRadius: 2.5)
            c.fill(lip, with: .color(color(t.foot, alpha: 0.78)))
        }
    }

    private var symbol: Path {
        switch module {
        case .cleanup:
            return Path(ellipseIn: CGRect(x: 44, y: 41, width: 75, height: 64))
        case .protection:
            return Path { p in
                p.move(to: CGPoint(x: 56, y: 81))
                p.addLine(to: CGPoint(x: 58, y: 49))
                p.addCurve(to: CGPoint(x: 67, y: 49), control1: CGPoint(x: 58, y: 41), control2: CGPoint(x: 67, y: 42))
                p.addLine(to: CGPoint(x: 67, y: 68))
                p.addLine(to: CGPoint(x: 69, y: 68))
                p.addLine(to: CGPoint(x: 69, y: 40))
                p.addCurve(to: CGPoint(x: 79, y: 40), control1: CGPoint(x: 69, y: 33), control2: CGPoint(x: 79, y: 33))
                p.addLine(to: CGPoint(x: 79, y: 67))
                p.addLine(to: CGPoint(x: 81, y: 67))
                p.addLine(to: CGPoint(x: 81, y: 37))
                p.addCurve(to: CGPoint(x: 91, y: 37), control1: CGPoint(x: 81, y: 30), control2: CGPoint(x: 91, y: 30))
                p.addLine(to: CGPoint(x: 91, y: 67))
                p.addLine(to: CGPoint(x: 93, y: 67))
                p.addLine(to: CGPoint(x: 93, y: 41))
                p.addCurve(to: CGPoint(x: 103, y: 41), control1: CGPoint(x: 93, y: 34), control2: CGPoint(x: 103, y: 34))
                p.addLine(to: CGPoint(x: 104, y: 74))
                p.addLine(to: CGPoint(x: 111, y: 66))
                p.addCurve(to: CGPoint(x: 119, y: 72), control1: CGPoint(x: 117, y: 58), control2: CGPoint(x: 124, y: 65))
                p.addLine(to: CGPoint(x: 104, y: 96))
                p.addCurve(to: CGPoint(x: 56, y: 81), control1: CGPoint(x: 90, y: 116), control2: CGPoint(x: 54, y: 105))
            }
        case .performance:
            return Path { p in
                p.move(to: CGPoint(x: 95, y: 39))
                p.addQuadCurve(to: CGPoint(x: 103, y: 45), control: CGPoint(x: 106, y: 31))
                p.addLine(to: CGPoint(x: 96, y: 62))
                p.addLine(to: CGPoint(x: 111, y: 62))
                p.addQuadCurve(to: CGPoint(x: 114, y: 70), control: CGPoint(x: 120, y: 63))
                p.addLine(to: CGPoint(x: 74, y: 102))
                p.addQuadCurve(to: CGPoint(x: 66, y: 97), control: CGPoint(x: 62, y: 111))
                p.addLine(to: CGPoint(x: 73, y: 77))
                p.addLine(to: CGPoint(x: 58, y: 77))
                p.addQuadCurve(to: CGPoint(x: 55, y: 70), control: CGPoint(x: 49, y: 76))
                p.closeSubpath()
            }
        case .applications:
            return Path { p in
                for degrees in [-39.0, 39.0] {
                    let bar = Path(roundedRect: CGRect(x: -5.6, y: -25, width: 11.2, height: 50), cornerRadius: 5.6)
                    p.addPath(bar, transform: CGAffineTransform(translationX: 82, y: 49)
                        .rotated(by: degrees * .pi / 180))
                }
                let dots: [(CGFloat, CGFloat, CGFloat)] = [
                    (48, 80, 4.5), (63, 79, 6.5), (85, 78, 6.5), (107, 79, 6.5), (120, 80, 4),
                    (51, 92, 5), (72, 90, 3), (82, 92, 4), (96, 90, 3), (113, 93, 4.5),
                    (63, 98, 2.5), (76, 101, 2.3), (91, 101, 2.3), (104, 98, 2.5), (83, 107, 2)
                ]
                for (x, y, radius) in dots {
                    p.addEllipse(in: CGRect(x: x-radius, y: y-radius, width: radius*2, height: radius*2))
                }
            }
        case .clutter:
            return Path { p in
                p.move(to: CGPoint(x: 47, y: 52))
                p.addQuadCurve(to: CGPoint(x: 54, y: 43), control: CGPoint(x: 47, y: 43))
                p.addLine(to: CGPoint(x: 69, y: 43))
                p.addCurve(to: CGPoint(x: 82, y: 51), control1: CGPoint(x: 76, y: 43), control2: CGPoint(x: 74, y: 51))
                p.addLine(to: CGPoint(x: 111, y: 51))
                p.addQuadCurve(to: CGPoint(x: 118, y: 58), control: CGPoint(x: 118, y: 51))
                p.addLine(to: CGPoint(x: 120, y: 91))
                p.addQuadCurve(to: CGPoint(x: 112, y: 98), control: CGPoint(x: 120, y: 98))
                p.addLine(to: CGPoint(x: 53, y: 98))
                p.addQuadCurve(to: CGPoint(x: 44, y: 90), control: CGPoint(x: 44, y: 98))
                p.closeSubpath()
            }
        }
    }
}
