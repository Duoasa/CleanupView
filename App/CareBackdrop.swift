import SwiftUI
import MetalKit
import OSLog

extension Color {
    init(care hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255)
    }
}

/// A low-frequency color field sits behind the window content. It needs
/// neither a full Retina-resolution texture nor constant SwiftUI updates.
struct CareBackdrop: View {
    let expanded: Bool
    let busy: Bool
    let detail: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(care: 0x752c95), Color(care: 0x421d7b), Color(care: 0x0c053a)],
                           startPoint: .topLeading, endPoint: .trailing)
            CareSky(position: expanded ? 0 : (detail ? 2 : 1), busy: busy,
                    animated: phase == .active && !reduced)
        }
        .clipShape(RoundedRectangle(cornerRadius: 23, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 23, style: .continuous)
                .strokeBorder(.white.opacity(0.15), lineWidth: 0.85)
        }
        .allowsHitTesting(false)
    }
}

private struct CareSky: NSViewRepresentable {
    let position: Float
    let busy: Bool
    let animated: Bool

    func makeNSView(context: Context) -> SkyView {
        let view = SkyView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.prepare()
        return view
    }

    func updateNSView(_ view: SkyView, context: Context) {
        view.update(position, busy: busy, animated: animated)
    }

    static func dismantleNSView(_ view: SkyView, coordinator: ()) {
        view.isPaused = true
        view.delegate = nil
    }
}

private final class SkyView: MTKView, MTKViewDelegate {
    private static let source = #"""
    #include <metal_stdlib>
    using namespace metal;

    vertex float4 skyVertex(uint i [[vertex_id]]) {
        return float4(i == 2 ? 3.0 : -1.0, i == 1 ? 3.0 : -1.0, 0.0, 1.0);
    }

    float cloud(float2 p, float2 origin, float2 radius) {
        float2 a = (p - origin) / radius;
        return exp(-dot(a,a));
    }

    fragment float4 skyFragment(float4 xy [[position]], constant float4 &u [[buffer(0)]]) {
        float2 p = xy.xy/u.xy;
        float t = u.z;
        float m = min(1.0,u.w);
        float d = max(0.0,u.w-1.0);
        float2 drift = float2(sin(t),sin(1.37*t)) * float2(0.065,0.087);
        float2 a = mix(float2(0.28,0.08),float2(0.52,0.04),m) + drift;
        float2 b = mix(float2(0.28,0.91),float2(0.12,0.68),m) - drift * 0.80;
        a.x += d * 0.36; b.y += d * 0.34;
        float3 color = float3(0.026,0.023,0.219);
        color += float3(0.373,0.138,0.344)*cloud(p,a,float2(0.37,0.47));
        color += float3(0.28,0.126,0.354)*cloud(p,b,float2(0.335,0.40));
        color += float3(0.095,0.036,0.089)*cloud(p,float2(0.01,0.29),float2(0.30,0.61))*(1.0-d);
        color += float3(0.163,0.028,0.077)*cloud(p,float2(0.44,0.47),float2(0.106,0.27))*(1.0-m);
        color += float3(0.107,0.016,0.021)*cloud(p,float2(1.02,1.05)-drift,float2(0.49,0.36));
        color += float3(0.147,0.067,0.124)*cloud(p,float2(0.54,0.97)+drift,float2(0.25,0.22));
        float noise = fract(52.982 * fract(dot(xy.xy, float2(0.06711056, 0.00583715)))) - 0.5;
        return float4(color + noise*0.009,1.0);
    }
    """#

    private var pipeline: (any MTLRenderPipelineState)?
    private var queue: (any MTLCommandQueue)?
    private var position: Float = 0
    private var target: Float = 0
    private var animated = false
    private var busy = false
    private var last: CFTimeInterval?
    private var tick: Float = 0

    func prepare() {
        isPaused = true
        enableSetNeedsDisplay = true
        autoResizeDrawable = false
        layer?.cornerRadius = 23
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        (layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        guard let device else { isHidden = true; return }
        do {
            let lib = try device.makeLibrary(source: Self.source, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = lib.makeFunction(name: "skyVertex")
            desc.fragmentFunction = lib.makeFunction(name: "skyFragment")
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: desc)
            queue = device.makeCommandQueue()
            delegate = self
        } catch {
            Logger().error("Smart Care background: \(error.localizedDescription)")
            isHidden = true
        }
    }

    override func layout() {
        super.layout()
        let size = CGSize(width: max(1,ceil(bounds.width)), height: max(1,ceil(bounds.height)))
        if drawableSize != size { drawableSize = size; needsDisplay = true }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(_ value: Float, busy: Bool, animated: Bool) {
        guard target != value || self.busy != busy || animated != self.animated || last == nil else { return }
        self.busy = busy
        target = value
        self.animated = animated
        if !animated { position = value }
        last = CACurrentMediaTime()
        preferredFramesPerSecond = busy ? 30 : 24
        let moving = animated && (busy || abs(target-position)>0.002)
        enableSetNeedsDisplay = !moving
        isPaused = !moving
        if !moving { needsDisplay = true }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let pipeline, let buffer = queue?.makeCommandBuffer(), let pass = currentRenderPassDescriptor,
              let drawable = currentDrawable, let encoder = buffer.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        let now = CACurrentMediaTime()
        let delta = Float(min(0.10, now - (last ?? now)))
        last = now
        position += (target - position) * (1 - exp(-delta*4.2))
        if animated && busy { tick += delta * 0.85 }
        var uniforms = SIMD4(Float(drawable.texture.width),Float(drawable.texture.height),tick,position)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms,length: MemoryLayout<SIMD4<Float>>.stride,index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
        if !isPaused && !busy && abs(position-target) < 0.002 {
            position = target
            isPaused = true
            enableSetNeedsDisplay = true
        }
    }
}
