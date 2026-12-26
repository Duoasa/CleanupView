import SwiftUI

struct CareSidebar: View {
    let session: CareSession
    let expanded: Bool
    @State private var hovered: Int?

    var body: some View {
        GeometryReader { geo in
            let height = max(41, min(51, (geo.size.height-154)/10.0))
            let gap = max(3, min(9,(geo.size.height-110-10*height)/10.0))
            VStack(spacing:gap) {
                row(0,"智能维护",enabled:true) {
                    CareMonitor().frame(width:24,height:19)
                } action: {
                    if session.review != nil { session.review = nil }
                    else if session.stage == .finished { session.reset() }
                }
                ForEach(CareModule.allCases) { module in
                    let available = session.stage == .results && !session.groups(for:module).isEmpty &&
                        !session.completed.contains(module)
                    row(module.rawValue+1,module.title,enabled: available) {
                        CareIcon(module:module)
                            .frame(width:22,height:22)
                            .saturation(0).brightness(0.115)
                    } action: { session.review = module }
                }
                row(6,"空间透镜",enabled:false) {
                    Image(systemName:"magnifyingglass")
                        .font(.system(size:11,weight:.heavy))
                        .foregroundStyle(Color(care:0x4f3f70))
                        .frame(width:19,height:18)
                        .background(.linearGradient(colors:[.white,Color(care:0xa293c0)],
                                                     startPoint:.top,endPoint:.bottom),
                                    in:RoundedRectangle(cornerRadius:5))
                        .shadow(color:.white.opacity(0.6),radius:0,y:1.5)
                }
                row(7,"云端清理",enabled:false) { symbol("icloud.fill") }
                Spacer(minLength:0)
                row(8,"我的工具",enabled:!session.busy && session.review == nil) {
                    symbol("square.3.layers.3d")
                } action: { session.settings = true }
                row(9,"我的活动",enabled:!session.busy && session.review == nil) {
                    symbol("waveform.path.ecg.rectangle.fill")
                } action: { session.log = true }
            }
            .environment(\.careRowHeight, height)
            .padding(.horizontal, 16)
            .padding(.top, min(67,geo.size.height*0.093))
            .padding(.bottom, min(20,geo.size.height*0.028))
            .overlay(alignment:.trailing) {
                Rectangle().fill(.linearGradient(colors:[.clear,.white.opacity(0.105),.clear],
                                                 startPoint:.top,endPoint:.bottom))
                    .frame(width:0.85)
            }
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName:name)
            .font(.system(size:18,weight:.bold))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(.linearGradient(colors:[.white,Color(care:0xb09bcd)],
                                             startPoint:.top,endPoint:.bottom))
    }

    private func row<Glyph: View>(_ id: Int, _ text: String, enabled: Bool,
                                  @ViewBuilder glyph: () -> Glyph, action: @escaping () -> Void = {}) -> some View {
        let active = id == 0
        return Button(action:action) {
            HStack(spacing:17) {
                glyph()
                    .shadow(color:.black.opacity(0.34), radius:1.5,y:2)
                    .frame(width:25,height:25)
                    .padding(.leading,expanded ? 19 : 13.5)
                if expanded {
                    Text(text).font(.system(size:14,weight:.regular))
                        .foregroundStyle(.white.opacity(0.94))
                        .lineLimit(1).fixedSize()
                        .transition(.opacity)
                }
                Spacer(minLength:0)
            }
            .modifier(CareRowSurface(active: active, hovered: hovered == id && enabled))
            .overlay(alignment: .topTrailing) {
                if active && !expanded {
                    CareStatusDot(session:session).offset(x:-1,y:-4)
                }
            }
        }
        .buttonStyle(CareRailButton())
        .accessibilityLabel(text)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(enabled ? text : "\(text) · 当前仅演示智能维护")
        .onHover { inside in
            if inside { hovered = id } else if hovered == id { hovered = nil }
        }
        .disabled(!enabled)
    }
}

private struct CareRailButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.68 : 1)
    }
}

private extension EnvironmentValues {
    @Entry var careRowHeight: CGFloat = 51
}

private struct CareRowSurface: ViewModifier {
    let active: Bool
    let hovered: Bool
    @Environment(\.careRowHeight) private var rowHeight

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius:17,style:.continuous)
        content
            .frame(height:rowHeight)
            .background {
                if active || hovered {
                    shape.fill(.linearGradient(colors:[.white.opacity(0.14),.white.opacity(0.042),.white.opacity(0.08)],
                                               startPoint:.topLeading,endPoint:.bottomTrailing))
                        .overlay(shape.strokeBorder(.linearGradient(colors:[.white.opacity(0.25),.white.opacity(0.035)],
                                                                    startPoint:.leading,endPoint:.trailing),lineWidth:0.8))
                        .opacity(active ? 1 : 0.55)
                }
            }
            .contentShape(shape)
    }
}

private struct CareStatusDot: View {
    let session: CareSession
    var body: some View {
        ZStack {
            if session.stage == .finished {
                Image(systemName:"checkmark").font(.system(size:13,weight:.bold))
            } else {
                Circle().fill(.white.opacity(0.24))
                if session.busy {
                    Circle().trim(from:0,to:session.progress)
                        .stroke(.white,lineWidth:2).rotationEffect(.degrees(-90))
                } else {
                    Circle().fill(Color(care:0xffdf84)).padding(4)
                        .shadow(color: .yellow,radius:3)
                }
            }
        }
        .frame(width:19,height:19)
    }
}
