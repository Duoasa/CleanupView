import SwiftUI

/// Coordinates in the monitor's projected plane. The hinged wiper, its
/// reflection, and the swept arc all share the same pair of pivot points.
struct CareMonitor: View, Animatable {
    nonisolated var travel: Double = 0
    nonisolated var animatableData: Double {
        get { travel }
        set { travel = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width/360, size.height/270)
            context.translateBy(x: (size.width - 360*scale)*0.5, y: (size.height - 270*scale)*0.5)
            context.scaleBy(x: scale, y: scale)
            let small = size.width < 50
            if !small {
                context.drawLayer { g in
                    g.addFilter(.blur(radius: 3.8))
                    g.fill(Path(ellipseIn: CGRect(x: 9, y: 253, width: 342, height: 9)),
                           with: .color(.black.opacity(0.34)))
                }
            }
            foot(&context)
            let shell = screen
            var side = context
            side.translateBy(x: 0, y: 9)
            side.fill(shell, with: gradient([0xc968c9,0xffa9ed,0xcb5ac9], 4, 355, horizontal: true))
            context.fill(shell, with: gradient([0xf6bcde,0xe586c7,0xbe47a7,0x8d2b93], 10, 193))
            var glass = context
            glass.clip(to: shell)
            glass.fill(shell, with: .radialGradient(Gradient(colors: [
                .white.opacity(0.81), Color(care: 0xffdaee).opacity(0.40), .clear
            ]), center: CGPoint(x: 208, y: 11), startRadius: 3, endRadius: 134))
            glass.fill(shell, with: .linearGradient(Gradient(colors: [
                Color(care: 0xf27ed5).opacity(0.32), .clear, Color(care: 0x5b177b).opacity(0.21)
            ]), startPoint: CGPoint(x: 0, y: 94), endPoint: CGPoint(x: 346, y: 145)))
            glass.fill(shell, with: .linearGradient(Gradient(colors: [
                .white.opacity(0.28), .clear
            ]), startPoint: CGPoint(x: 345, y: 36), endPoint: CGPoint(x: 294, y: 79)))
            if !small {
                var arc = Path()
                arc.move(to: CGPoint(x: 73,y: 29))
                arc.addQuadCurve(to: CGPoint(x: 289,y: 29), control: CGPoint(x: 181,y: 26))
                arc.addLine(to: CGPoint(x: 330,y: 153))
                arc.addQuadCurve(to: CGPoint(x: 24,y: 153), control: CGPoint(x: 177,y: 181))
                arc.closeSubpath()
                glass.fill(arc, with: .linearGradient(Gradient(colors: [
                    Color(care: 0xdc5bac).opacity(0.12),Color(care: 0x63104d).opacity(0.31)
                ]), startPoint: CGPoint(x: 170,y: 39), endPoint: CGPoint(x: 170,y: 164)))
            }
            context.stroke(shell, with: .color(.white.opacity(0.24)), lineWidth: 0.9)
            wiper(&context, small: small)
        }
        .aspectRatio(4/3, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private func gradient(_ colors: [UInt32], _ a: CGFloat, _ b: CGFloat,
                          horizontal: Bool = false) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: colors.map { Color(care:$0) }),
                        startPoint: horizontal ? CGPoint(x:a,y:0) : CGPoint(x:0,y:a),
                        endPoint: horizontal ? CGPoint(x:b,y:0) : CGPoint(x:0,y:b))
    }

    private func foot(_ g: inout GraphicsContext) {
        g.fill(Path(CGRect(x:117,y:175,width:126,height:76)),
               with: gradient([0x9b88b4,0xc8c0e2,0xf4f2ff], 189, 248))
        g.fill(Path(CGRect(x:117,y:175,width:126,height:76)),
               with: .linearGradient(Gradient(colors: [.white.opacity(0.57),.clear,.white.opacity(0.46)]),
                                     startPoint: CGPoint(x:117,y:210), endPoint: CGPoint(x:243,y:210)))
        var logo = Path()
        logo.addArc(center: CGPoint(x: 180, y: 221), radius: 11,
                    startAngle: .degrees(0), endAngle: .degrees(270), clockwise: false)
        g.stroke(logo, with: .color(Color(care: 0x958cbb).opacity(0.57)),
                 style: StrokeStyle(lineWidth: 7,lineCap: .round))
        let base = Path(roundedRect: CGRect(x:106,y:254,width:148,height:8), cornerRadius: 2)
        g.fill(base, with: gradient([0x8973a2,0xf4efff,0xded7ee,0xeceafa,0xc7bbd7,0xf8f6ff,0x816f97],
                                    106,254,horizontal:true))
        var rim = Path()
        rim.addLines([CGPoint(x:117,y:248),CGPoint(x:243,y:248),CGPoint(x:254,y:254),CGPoint(x:106,y:254)])
        rim.closeSubpath()
        g.fill(rim, with: gradient([0xfefaff,0xbbacd1,0xfffbff],248,254))
    }

    private var screen: Path {
        Path { p in
            p.move(to: CGPoint(x:65,y:9))
            p.addQuadCurve(to: CGPoint(x:295,y:9),control: CGPoint(x:180,y:4))
            p.addQuadCurve(to: CGPoint(x:325,y:26),control: CGPoint(x:320,y:10))
            p.addQuadCurve(to: CGPoint(x:357,y:160),control: CGPoint(x:347,y:107))
            p.addQuadCurve(to: CGPoint(x:333,y:184),control: CGPoint(x:362,y:184))
            p.addQuadCurve(to: CGPoint(x:27,y:184),control: CGPoint(x:178,y:187))
            p.addQuadCurve(to: CGPoint(x:3,y:160),control: CGPoint(x:-2,y:184))
            p.addQuadCurve(to: CGPoint(x:35,y:26),control: CGPoint(x:15,y:96))
            p.addQuadCurve(to: CGPoint(x:65,y:9),control: CGPoint(x:40,y:10))
            p.closeSubpath()
        }
    }

    private func wiper(_ g: inout GraphicsContext, small: Bool) {
        let theta = travel * .pi
        let x = 180 + 125 * cos(theta)
        let y = 68 + 34 * sin(theta)
        let angle = 0.39 * cos(theta)
        let pivot = CGPoint(x:180,y:7)
        let joint = CGPoint(x:x,y:y)
        var arm = Path()
        arm.move(to: pivot)
        arm.addLine(to: joint)
        var blade = Path()
        blade.move(to: CGPoint(x: x - 43*sin(angle), y: y - 40))
        blade.addLine(to: CGPoint(x: x + 74*sin(angle), y: y + 79))
        let shadow = Color(care: 0x6e1b76)
        let bar = StrokeStyle(lineWidth: small ? 18 : 10.5, lineCap: .round)
        let strip = StrokeStyle(lineWidth: small ? 21 : 16, lineCap: .round)
        if !small {
            var cast = g
            cast.translateBy(x: -6, y: 17)
            cast.clip(to: Path(CGRect(x: -12, y: 12, width: 380, height: 138)))
            cast.stroke(arm, with: .color(shadow.opacity(0.32)), style: bar)
            cast.stroke(blade, with: .color(shadow.opacity(0.18)), style: strip)
        }
        let white = small ? Color(care: 0x642460) : .white
        g.stroke(blade, with: small ? .color(white) : gradient([0xfff7ff,0xdeccee,0x9282b9,0xe9d8fa],30,151), style:strip)
        if !small {
            var slit = Path()
            slit.move(to: joint)
            slit.addLine(to: CGPoint(x:x+44*sin(angle),y:y+48))
            g.stroke(slit, with: gradient([0x625490,0xb89ad2],78,121),
                     style: StrokeStyle(lineWidth:3, lineCap:.round))
            var edge = g
            edge.translateBy(x:-1,y:5)
            edge.stroke(arm, with: gradient([0x9562a9,0xc68bc5,0x8d709d],15,78), style:bar)
        }
        g.stroke(arm, with: small ? .color(white) : gradient([0xffffff,0xf8edff,0xd1c4e3],10,73),style:bar)
        for point in [pivot,joint] {
            let rect = CGRect(x:point.x-8,y:point.y-5,width:16,height:10)
            g.fill(Path(ellipseIn:rect.offsetBy(dx:0,dy:4)),with:gradient([0x643e83,0xe3dbfc,0x74548f],
                                                                        point.x-8,point.x+8,horizontal:true))
            g.fill(Path(ellipseIn:rect),with:gradient([0xffffff,0xc3b7dd],point.y-5,point.y+6))
        }
    }
}
