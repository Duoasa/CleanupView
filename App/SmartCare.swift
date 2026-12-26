import SwiftUI

struct SmartCare: View {
    @Bindable var session: CareSession
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var poised = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height - 32
            let expanded = session.stage == .welcome
            let rail: CGFloat = expanded ? min(252, max(202, w * 0.21)) : 84
            let detail = session.review != nil
            let top = CGPoint(x: (w + rail)/2, y: h/2)

            ZStack(alignment: .topLeading) {
                CareBackdrop(expanded: expanded, busy: session.busy, detail: detail)
                    .frame(width: w, height: h)
                CareDragSurface().frame(width: w, height: 52)

                if expanded {
                    WelcomePanel(hovering: poised)
                        .frame(width: w-rail, height: h-32)
                        .position(x: top.x, y: top.y-16)
                        .transition(reduced ? .opacity : .scale(scale: 0.95).combined(with: .opacity))
                    Text("CleanupView  ·  样本模式")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.53))
                        .position(x: w-105, y: h-32)
                } else if let module = session.review {
                    CareManager(session: session, module: module) { session.review = nil }
                        .id(module)
                        .frame(width: w-rail-10, height: h-20)
                        .position(x: top.x-5, y: top.y)
                        .transition(reduced ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                } else {
                    CareBoard(session: session)
                        .frame(width: w-rail, height: h)
                        .position(top)
                        .transition(reduced ? .opacity : .scale(scale: 0.94).combined(with: .opacity))
                }

                CareSidebar(session: session, expanded: expanded)
                    .frame(width: rail, height: h)
                if !detail && session.stage != .finished {
                    CareAction(session: session, hovering: $poised)
                        .frame(width: 96, height: 96)
                        .position(x: top.x, y: h-18)
                        .transition(reduced ? .opacity : .scale(scale: 0.82).combined(with: .opacity))
                }
            }
            .frame(width: w,height: h+32,alignment: .topLeading)
            .animation(reduced ? nil : .spring(response: 0.48,dampingFraction: 0.87), value: expanded)
            .animation(reduced ? nil : .easeInOut(duration: 0.26), value: detail)
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(CareWindow())
        .preferredColorScheme(.dark)
        .sheet(isPresented: $session.settings) { CareScope(session: session) }
        .sheet(isPresented: $session.log) { CareActivity(session: session) }
        .alert("重新开始智能维护？", isPresented: $session.confirmRestart) {
            Button("取消",role:.cancel) {}
            Button("重新开始") { session.reset() }
        } message: { Text("本次扫描结果和勾选将清除。你可以在首页重新扫描。") }
        .onExitCommand {
            if session.review != nil { session.review = nil }
            else if session.busy { session.stop() }
        }
        .onDisappear { if session.busy { session.stop() } }
    }
}

private struct CareWindow: NSViewRepresentable {
    final class Host: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.hasShadow = true
            window.invalidateShadow()
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) {}
}

private struct CareDragSurface: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.zoom(nil) }
            else { window?.performDrag(with: event) }
        }
    }
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
}

private struct WelcomePanel: View {
    let hovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var wipe = false

    var body: some View {
        GeometryReader { geo in
            let unit = min(1.12, geo.size.width/948, geo.size.height/645)
            HStack(spacing: 60*unit) {
                CareMonitor(travel: wipe ? 1 : 0)
                    .frame(width: 360*unit, height: 270*unit)
                    .shadow(color: Color(care: 0xfa63ee).opacity(0.17),radius: 40)
                    .offset(y: 7*unit)
                    .onHover { if $0 { swing() } }
                VStack(alignment: .leading,spacing: 0) {
                    Text("智能维护")
                        .font(.system(size: 43*unit,weight: .light))
                        .tracking(0.2)
                    Text("快速完成日常清理、系统优化和安全检查。")
                        .font(.system(size: 17.5*unit,weight: .regular))
                        .lineSpacing(3*unit)
                        .foregroundStyle(.white.opacity(0.74))
                        .frame(maxWidth: 350*unit,alignment: .leading)
                        .fixedSize(horizontal: false,vertical: true)
                        .padding(.top, 13*unit)
                        .padding(.bottom, 39*unit)
                    VStack(alignment: .leading,spacing: 24*unit) {
                        feature("快速扫描","clock.fill",unit)
                        feature("系统优化","gearshape.fill",unit)
                        feature("安全检查","checkmark.shield.fill",unit)
                    }
                }
                .frame(width: 414*unit,alignment: .leading)
            }
            .foregroundStyle(.white)
            .position(x: geo.size.width/2, y: geo.size.height/2)
        }
        .onChange(of: hovering) { _, inside in if inside { swing() } }
    }

    private func swing() {
        guard !reduced, !wipe else { return }
        withAnimation(.timingCurve(0.4,0.02,0.55,1,duration:0.58).repeatCount(2,autoreverses:true)) {
            wipe = true
        } completion: { wipe = false }
    }

    private func feature(_ label: String, _ glyph: String, _ unit: CGFloat) -> some View {
        HStack(spacing: 20*unit) {
            Image(systemName: glyph)
                .font(.system(size: 16*unit,weight: .bold))
                .foregroundStyle(.linearGradient(colors: [.white,Color(care:0xba91e8)],
                                                  startPoint:.top,endPoint:.bottom))
                .shadow(color:.black.opacity(0.28),radius:1,y:1)
                .frame(width: 28*unit,height: 28*unit)
                .background {
                    RoundedRectangle(cornerRadius:8*unit,style:.continuous)
                        .fill(.linearGradient(colors:[Color(care:0xb181f1),Color(care:0x6132a8)],
                                              startPoint:.topLeading,endPoint:.bottomTrailing))
                        .overlay(RoundedRectangle(cornerRadius:8*unit,style:.continuous)
                            .strokeBorder(.white.opacity(0.16),lineWidth:0.75))
                }
            Text(label).font(.system(size: 15*unit,weight: .medium))
        }
    }
}

private struct CareAction: View {
    let session: CareSession
    @Binding var hovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let label = session.busy ? "停止" : (session.stage == .results ? "运行" : "扫描")
        Button { session.activate() } label: {
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [Color(care:0x5d257e), Color(care:0x872cb2),
                                                 Color(care:0xc842d2)],
                                         center: UnitPoint(x:0.48,y:0.60),startRadius:0,endRadius:60))
                    .overlay(Circle().strokeBorder(.linearGradient(colors: [.white.opacity(0.98),.white.opacity(0.52)],
                                                                     startPoint:.topLeading,endPoint:.bottomTrailing),
                                                   lineWidth: 1.5))
                    .shadow(color: .black.opacity(0.38), radius: 3, y: 2)
                    .background {
                        ZStack {
                            Ellipse()
                                .fill(.radialGradient(colors:[Color(care:0xf5a48e).opacity(0.85),.clear],
                                                      center:.center,startRadius:0,endRadius:63))
                                .frame(width:128,height:128).offset(x:19,y:-14)
                            Ellipse()
                                .fill(.radialGradient(colors:[Color(care:0x907aff),.clear],
                                                      center:.center,startRadius:0,endRadius:61))
                                .frame(width:128,height:128).offset(x:-38,y:5)
                        }
                        .frame(width:230,height:186)
                        .opacity(hovering ? 0.78 : 0.50)
                        .mask(LinearGradient(stops:[.init(color:.white,location:0.42),
                                                    .init(color:.clear,location:0.59)],
                                             startPoint:.top,endPoint:.bottom))
                        .allowsHitTesting(false)
                    }
                if session.busy {
                    Circle().trim(from: 0,to: session.progress)
                        .stroke(.white.opacity(0.94),style: StrokeStyle(lineWidth:4.8,lineCap:.round))
                        .padding(2.4)
                        .rotationEffect(.degrees(-90))
                        .animation(reduced ? nil : .linear(duration:0.076),value:session.progress)
                }
                Text(label).font(.system(size:17,weight:.medium))
                    .foregroundStyle(.white)
                    .shadow(color:.black.opacity(0.35),radius:2)
                    .id(label).transition(.opacity)
            }
            .frame(width:96,height:96)
            .contentShape(Circle())
        }
        .buttonStyle(OrbPress(hovering:hovering))
        .keyboardShortcut(.defaultAction)
        .accessibilityLabel(label)
        .accessibilityValue(session.busy ? session.progress.formatted(.percent) : "")
        .disabled(!session.canAct)
        .opacity(session.canAct ? 1 : 0.54)
        .onHover { hovering = $0 }
        .onChange(of: session.stage) { _,_ in hovering = false }
    }

    struct OrbPress: ButtonStyle {
        let hovering: Bool
        @Environment(\.accessibilityReduceMotion) private var reduced
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .brightness(configuration.isPressed ? -0.055 : (hovering ? 0.085 : 0))
                .scaleEffect(reduced ? 1 : (configuration.isPressed ? 0.935 : (hovering ? 1.035 : 1)))
                .animation(reduced ? nil : .spring(response:0.23,dampingFraction:0.72),value:configuration.isPressed)
                .animation(reduced ? nil : .easeOut(duration:0.15), value:hovering)
        }
    }
}
