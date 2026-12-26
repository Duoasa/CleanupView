import SwiftUI

extension CareModule {
    var accent: Color {
        switch self {
        case .cleanup: Color(care:0x8ff9a5)
        case .protection: Color(care:0xf37bc4)
        case .performance: Color(care:0xffb364)
        case .applications: Color(care:0x77b5ff)
        case .clutter: Color(care:0x86ebcf)
        }
    }
    var scanningTitle: String {
        switch self {
        case .cleanup: "正在查找垃圾文件…"
        case .protection: "正在检查安全威胁…"
        case .performance: "正在检查系统性能…"
        case .applications: "正在查找可用更新…"
        case .clutter: "正在查找重复下载…"
        }
    }
    var actionTitle: String {
        switch self {
        case .cleanup: "正在清理垃圾文件…"
        case .protection: "正在移除模拟威胁…"
        case .performance: "正在执行维护任务…"
        case .applications: "正在更新应用程序…"
        case .clutter: "正在整理重复下载…"
        }
    }
    var completedVerb: String {
        switch self {
        case .cleanup: "已清理"
        case .protection,.clutter: "已移除"
        case .performance: "已完成"
        case .applications: "已更新"
        }
    }
    var verb: String {
        switch self {
        case .cleanup: "待清理"
        case .protection,.clutter: "待移除"
        case .performance: "待运行"
        case .applications: "待安装"
        }
    }
    func summary(for items: [CareItem]) -> String {
        switch self {
        case .cleanup: "\(diskSize(items.reduce(0) { $0 + $1.bytes })) 垃圾文件"
        case .protection: "\(items.count) 个模拟威胁"
        case .performance: "\(items.count) 项任务"
        case .applications: "\(items.count) 个可用更新"
        case .clutter: "\(items.count) 个重复下载项"
        }
    }
}

struct CareBoard: View {
    let session: CareSession
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var complete: Bool { session.stage == .finished }

    var body: some View {
        GeometryReader { geo in
            let width = min(1070,geo.size.width-62)
            let h = geo.size.height
            let margin = min(165,h*0.228)
            let bottom = min(81,h*0.112)
            let top = session.busy ? min(70,h*0.098) : margin
            let gridHeight = min(635,h-top-bottom)
            let gap: CGFloat = width < 880 ? 12 : 16
            let grid = CareGrid(width:width,height:gridHeight,gap:gap,active:session.current)
            ZStack(alignment:.topLeading) {
                Text("智能维护")
                    .font(.system(size:14,weight:.semibold))
                    .foregroundStyle(.white.opacity(0.69))
                    .position(x:geo.size.width/2,y:26)
                    .allowsHitTesting(false)
                if !session.busy {
                    Button { session.startOver() } label: {
                        Label("重新开始",systemImage: complete ? "chevron.left" : "arrow.counterclockwise")
                            .font(.system(size:14,weight:.medium))
                            .foregroundStyle(.white.opacity(0.77))
                            .padding(7)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top,10)
                    .padding(.leading,25)

                    Text(complete ? "大功告成！你的 Mac 已完成维护" : "任务已准备就绪，看看发现了什么")
                        .font(.system(size: min(31,geo.size.width*0.030),weight:.regular))
                        .foregroundStyle(.white)
                        .position(x:geo.size.width/2,y:top * 0.67)
                        .transition(.opacity)
                }
                ForEach(CareModule.allCases) { module in
                    let rect = grid.rect(module)
                    CareTile(session:session,module:module)
                        .frame(width:rect.width, height:rect.height)
                        .position(x:rect.midX+(geo.size.width-width)/2,y:rect.midY+top)
                }
                if complete || session.settingsChanged {
                    HStack {
                        if complete {
                            Text("样本模式").foregroundStyle(.white.opacity(0.58))
                            Spacer()
                            Button("查看日志") { session.log = true }.buttonStyle(CareGlassButton())
                        } else if !session.busy {
                            Button("按新设置重新扫描") { session.scan() }
                                .buttonStyle(CareGlassButton()).disabled(!session.hasScope)
                            Spacer()
                        }
                    }
                    .font(.system(size:12.5,weight:.medium))
                    .frame(width:width)
                    .position(x:geo.size.width/2,y:h-bottom*0.49)
                }
            }
            .animation(reduced ? nil : .spring(response:0.53,dampingFraction:0.9),value:session.current)
            .animation(reduced ? nil : .easeInOut(duration:0.25), value:session.stage)
        }
    }
}

/// The same five views stay on screen. Space is redistributed between rows
/// and columns as the active job changes; there are no duplicate snapshots.
private struct CareGrid {
    let width: CGFloat
    let height: CGFloat
    let gap: CGFloat
    let active: CareModule?

    func rect(_ module: CareModule) -> CGRect {
        let a = active?.rawValue ?? -1
        let running = active != nil
        let onTop = a < 3
        let rowHeight = (height-gap) * (running ? (onTop ? 0.70 : 0.30) : 0.50)
        let left = (width-2*gap) * (running && onTop ? 0.207 : 1/3)
        let wide = width - 2*(left+gap)
        let w1 = a == 0 ? wide : left
        let w2 = a == 1 ? wide : left
        let split = (width-gap) * (running ? [0.578,0.5,0.422,0.68,0.32][a] : 0.5)
        switch module {
        case .cleanup: return CGRect(x:0,y:0,width:w1,height:rowHeight)
        case .protection: return CGRect(x:w1+gap,y:0,width:w2,height:rowHeight)
        case .performance: return CGRect(x:w1+w2+2*gap,y:0,width:width-w1-w2-2*gap,height:rowHeight)
        case .applications: return CGRect(x:0,y:rowHeight+gap,width:split,height:height-rowHeight-gap)
        case .clutter: return CGRect(x:split+gap,y:rowHeight+gap,width:width-split-gap,height:height-rowHeight-gap)
        }
    }
}

private struct CareTile: View {
    let session: CareSession
    let module: CareModule
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hover = false
    private var disabled: Bool { session.groups(for:module).isEmpty }
    private var skipped: Bool { session.skipped.contains(module) }
    private var done: Bool { session.completed.contains(module) }
    private var active: Bool { session.current == module }
    private var scanning: Bool { session.stage == .scanning }
    private var choosing: Bool { session.stage == .results && !done }
    private var waiting: Bool { scanning && !done && !disabled }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius:16,style:.continuous)
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment:.topLeading) {
                shape.fill(.white.opacity(0.064))
                if !skipped && !disabled {
                    illumination(size)
                }
                if active {
                    if scanning { CareLooking(session:session,module:module) }
                    else { CareRunning(session:session,module:module) }
                } else {
                    emblem(size)
                    labels(size)
                }
            }
            .frame(width:size.width,height:size.height)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(.linearGradient(colors:[.white.opacity(hover && choosing ? 0.36 : 0.20),
                                                           .white.opacity(0.05),.white.opacity(0.07)],
                                                   startPoint:.topLeading,endPoint:.bottomTrailing),lineWidth:1)
            }
            .onHover { hover = $0 }
            .animation(reduced ? nil : .easeOut(duration:0.22), value:skipped)
            .animation(reduced ? nil : .easeOut(duration:0.16), value:hover)
            .animation(reduced ? nil : .easeInOut(duration:0.26), value:active)
        }
    }

    @ViewBuilder private func illumination(_ size: CGSize) -> some View {
        if active && scanning {
            LinearGradient(colors:[.white.opacity(0.035),module.accent.opacity(0.5),module.accent.opacity(0.96)],
                           startPoint:.top,endPoint:.bottom)
        } else {
            RadialGradient(colors:[module.accent.opacity(active ? 0.81 : 0.65),module.accent.opacity(active ? 0.48 : 0.24),
                                   module.accent.opacity(0)],
                           center:UnitPoint(x:0.93,y:active ? 0.49 : 0.23),startRadius:0,
                           endRadius:active ? size.width*0.90 : min(225,max(160,size.width*0.55)))
            .opacity(waiting ? 0.45 : 1)
        }
    }

    private func emblem(_ size: CGSize) -> some View {
        let side = waiting ? min(255,max(178,size.height*0.63)) : min(172,max(117,size.width * 0.55))
        let tall = size.height > size.width
        let x = waiting ? size.width * 0.5 : size.width - side*0.19
        let y = waiting ? (tall ? size.height * 0.50 : size.height * 0.97) : side*0.27
        return CareIcon(module:module)
            .frame(width:side,height:side)
            .saturation(disabled || skipped ? 0 : 1)
            .opacity(waiting ? 0.50 : (session.busy ? 0.71 : 0.94))
            .scaleEffect(hover && choosing && !reduced ? 1.046 : 1)
            .position(x:x,y:y)
            .allowsHitTesting(false)
    }

    private func labels(_ size: CGSize) -> some View {
        let narrow = size.width < 265
        let small = size.height < 180
        let picked = session.chosen(module)
        let metric = module.summary(for: picked.isEmpty ? session.items(module) : picked)
        return VStack(alignment:.leading,spacing:4) {
            HStack(spacing:9) {
                if choosing && !disabled {
                    Button { session.toggleModule(module) } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius:6).fill(.white.opacity(0.115))
                            RoundedRectangle(cornerRadius:6).strokeBorder(.white.opacity(0.18),lineWidth:0.85)
                            if !skipped {
                                Image(systemName:"checkmark").font(.system(size:14,weight:.bold))
                            }
                        }
                        .frame(width:23,height:23)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel((skipped ? "选择" : "跳过") + module.title)
                    .accessibilityAddTraits(skipped ? [] : .isSelected)
                }
                Text(module.title).font(.system(size:15,weight:.semibold))
                    .foregroundStyle(.white.opacity(0.81))
                Spacer(minLength:0)
            }
            Spacer(minLength:1)
            if !waiting {
                Text(disabled ? "没有结果" : metric)
                    .font(.system(size:small ? 22 : (narrow ? 25 : 30),weight:.medium))
                    .minimumScaleFactor(0.64)
                    .lineLimit(narrow ? 2 : 1)
                    .foregroundStyle(.white.opacity(disabled ? 0.65 : 1))
                    .contentTransition(.numericText())
                    .padding(.bottom,small ? 1 : 3)
                HStack(spacing:6) {
                    status
                    Spacer(minLength:1)
                    if choosing {
                        Button(disabled ? "启用" : "检查") {
                            if disabled { session.settings = true } else { session.review = module }
                        }
                        .buttonStyle(CareGlassButton())
                        .accessibilityLabel(disabled ? "启用\(module.title)" : "检查\(module.title)")
                    }
                }
                .frame(minHeight:small ? 20 : 28)
            }
        }
        .foregroundStyle(.white)
        .padding(.leading,narrow ? 15 : 19)
        .padding(.trailing,12)
        .padding(.top,16)
        .padding(.bottom,13)
        .frame(width:size.width,height:size.height,alignment:.topLeading)
    }

    private var status: some View {
        let success = done && !scanning
        let label: String = {
            if disabled { return "已在设置中停用" }
            if skipped { return "已跳过" }
            if success { return module.completedVerb }
            if session.stage == .running { return "等待中…" }
            return module.verb
        }()
        return HStack(spacing:6) {
            if success { Image(systemName:"checkmark.circle.fill").font(.system(size:13)) }
            Text(label).lineLimit(1).minimumScaleFactor(0.78)
        }
        .foregroundStyle(success ? Color(care:0x9eea8a) : .white.opacity(0.73))
        .font(.system(size:15))
    }
}

struct CareGlassButton: ButtonStyle {
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius:8,style:.continuous)
        configuration.label
            .font(.system(size:13,weight:.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal,15)
            .frame(height:32)
            .background(shape.fill(.white.opacity(configuration.isPressed ? 0.28 : (hover ? 0.22 : 0.13))))
            .overlay(shape.strokeBorder(.linearGradient(colors:[.white.opacity(0.27),.white.opacity(0.06)],
                                                        startPoint:.top,endPoint:.bottom), lineWidth:0.8))
            .contentShape(shape)
            .onHover { hover = $0 }
    }
}

private struct CareLooking: View {
    let session: CareSession
    let module: CareModule
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var rise = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let side = min(h*0.57,w*0.53)
            let items = session.items(module)
            let index = min(items.count-1,Int(session.step * Double(min(7,items.count))))
            VStack(spacing:0) {
                Text(module.scanningTitle)
                    .font(.system(size:min(36,w*0.064),weight:.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength:0)
                CareIcon(module:module)
                    .frame(width:side,height:side)
                    .rotation3DEffect(.degrees(!reduced && rise ? 8 : -3),axis:(x:1,y:0.45,z:0))
                    .offset(y: !reduced && rise ? -5 : 1)
                    .shadow(color:.black.opacity(0.22),radius:18,y:10)
                Spacer(minLength:0)
                Text(index >= 0 ? items[index].name : module.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .font(.system(size:14))
                    .foregroundStyle(.black.opacity(0.62))
                    .padding(.horizontal,20)
            }
            .frame(width:w,height:h*0.87)
            .position(x:w/2,y:h/2)
        }
        .onAppear {
            if !reduced { withAnimation(.easeInOut(duration:0.72).repeatForever(autoreverses:true)) { rise = true } }
        }
    }
}

private struct CareRunning: View {
    let session: CareSession
    let module: CareModule

    private var tasks: [(name:String,symbol:String,amount:Int64)] {
        if module == .cleanup {
            return session.groups(for:module).compactMap { group in
                let picked = group.items.flatMap(\.leaves).filter { session.isSelected($0) }
                guard !picked.isEmpty else { return nil }
                return (group.name,group.symbol,picked.reduce(0) { $0 + $1.bytes })
            }
        }
        return session.chosen(module).map { ($0.name,$0.symbol,$0.bytes) }
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let rows = tasks
            let position = Int(Double(rows.count)*session.step)
            let start = max(0,min(position-1,rows.count-4))
            let end = min(start + 4,rows.count)
            ZStack {
                CareIcon(module:module)
                    .frame(width:h*0.85,height:h*0.85)
                    .position(x:w*0.99,y:h*0.54)
                Text(module.actionTitle)
                    .font(.system(size:min(35,w*0.061),weight:.semibold))
                    .position(x:w/2,y:h*0.13)
                VStack(spacing:0) {
                    ForEach(start..<end,id:\.self) { i in
                        HStack(spacing:10) {
                            Image(systemName:rows[i].symbol)
                                .font(.system(size:17,weight:.semibold))
                                .frame(width:32,height:32)
                                .background(module.accent.opacity(0.41),in:RoundedRectangle(cornerRadius:8))
                            Text(rows[i].name).lineLimit(1)
                            Spacer(minLength:0)
                            if rows[i].amount > 0 {
                                Text(diskSize(rows[i].amount)).foregroundStyle(.white.opacity(0.82))
                            }
                            if i < position {
                                Image(systemName:"checkmark").frame(width:18)
                            } else if i == position {
                                ProgressView().controlSize(.small).frame(width:18)
                            } else {
                                Circle().fill(.white.opacity(0.25)).frame(width:10,height:10).frame(width:18)
                            }
                        }
                        .font(.system(size:13,weight:.medium))
                        .frame(height:h*0.16)
                    }
                }
                .frame(width:w*0.61,height:h*0.66,alignment:.top)
                .position(x:w*0.38,y:h*0.595)
            }
            .foregroundStyle(.white)
        }
    }
}
