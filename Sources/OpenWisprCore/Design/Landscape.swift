import AppKit
import MetalKit
import SwiftUI

/// What the landscape behind the window shows. Screens write to it; the renderer reads it for every
/// frame, so scrolling and hovering never rebuild SwiftUI views.
@MainActor
final class LandscapeState: ObservableObject {
    /// Distance from the top of the window to where the ridges fade into the ground.
    var foot: CGFloat = 200 { didSet { changed() } }
    /// Where time zero is. The art to the left of it, under the sidebar and list, is a mirror image.
    var start: CGFloat = 0 { didSet { changed() } }
    /// The moment under the pointer, from 0 to 1.
    var pointed: CGFloat? { didSet { changed() } }
    /// Set when another screen appears, so its landscape rises into place instead of jumping.
    fileprivate var glideUntil = Date.distantPast
    fileprivate(set) var map = VoiceMap()
    fileprivate var previous = VoiceMap().voices
    fileprivate var shownAt = Date.distantPast
    fileprivate var redraw: () -> Void = {}

    func show(_ next: VoiceMap, animated: Bool = true) {
        guard next != map else { return }
        previous = animated ? currentVoices(at: Date()) : next.voices
        map = next
        shownAt = animated ? Date() : .distantPast
        changed()
    }

    func glide() { glideUntil = Date().addingTimeInterval(0.7) }

    fileprivate func currentVoices(at now: Date) -> [SIMD4<Float>] {
        let progress = Float(now.timeIntervalSince(shownAt) / 0.7)
        guard progress < 1 else { return map.voices }
        let mix = 1 - pow(1 - max(0, progress), 3)
        return zip(previous, map.voices).map { $0 + ($1 - $0) * mix }
    }

    fileprivate func isMoving(at now: Date) -> Bool {
        now.timeIntervalSince(shownAt) < 0.7 || now < glideUntil
    }

    private func changed() { redraw() }
}

/// Fills the window behind the glass: the landscape at the top, and slow light in the ground below it.
struct LandscapeBackdrop: View {
    let state: LandscapeState
    /// The art is out of focus where the sidebar is.
    var hasSidebar = true

    var body: some View {
        EditorialPaper.ground
            .overlay { LandscapeView(state: state, hasSidebar: hasSidebar) }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

/// Clear space at the top of a scrolling screen. The landscape shows through it and moves with it.
struct LandscapeSpace: View {
    let state: LandscapeState
    let height: CGFloat
    /// How far the content below reaches up into the faded part of the art.
    static let overlap: CGFloat = 76

    var body: some View {
        Color.clear
            .frame(height: height)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { bottom in
                state.foot = bottom + Self.overlap
            }
            // Not reset when it disappears: the next screen has already set its own by then.
            .onAppear { state.glide() }
    }
}

private struct LandscapeView: NSViewRepresentable {
    let state: LandscapeState
    let hasSidebar: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> LandscapeMetalView { LandscapeMetalView(state: state, hasSidebar: hasSidebar) }
    func updateNSView(_ view: LandscapeMetalView, context: Context) { view.reduceMotion = reduceMotion }
}

private final class LandscapeMetalView: MTKView, MTKViewDelegate {
    private let state: LandscapeState
    private let hasSidebar: Bool
    private let queue: (any MTLCommandQueue)?
    private let pipeline: (any MTLRenderPipelineState)?
    private var shownFoot: CGFloat = 0
    private var time: Double = 0
    private var lastFrame = Date()
    private var observers: [any NSObjectProtocol] = []
    var reduceMotion = false { didSet { updatePace() } }

    /// Matches `Uniforms` in the shader.
    private struct Uniforms {
        var size: SIMD2<Float>
        var scale: Float
        var start: Float
        var foot: Float
        var time: Float
        var pointed: Float
        var day: Float
        /// How many people have ridges of their own.
        var people: Float
        var sidebar: Float
    }

    init(state: LandscapeState, hasSidebar: Bool) {
        self.state = state
        self.hasSidebar = hasSidebar
        let device = MTLCreateSystemDefaultDevice()
        queue = device?.makeCommandQueue()
        pipeline = Self.sharedPipeline
        super.init(frame: .zero, device: device)
        colorPixelFormat = .bgra8Unorm
        (layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        delegate = self
        isPaused = true
        enableSetNeedsDisplay = true
        state.redraw = { [weak self] in self?.updatePace() }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Compiled once, however often the window's views are rebuilt.
    private static let sharedPipeline = MTLCreateSystemDefaultDevice().flatMap { makePipeline($0) }

    /// Compiled here because `swift build` cannot compile .metal files.
    private static func makePipeline(_ device: any MTLDevice) -> (any MTLRenderPipelineState)? {
        guard let library = try? device.makeLibrary(source: shader, options: nil) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "cover")
        descriptor.fragmentFunction = library.makeFunction(name: "landscape")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { return }
        let names = [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification, NSWindow.didChangeOcclusionStateNotification]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updatePace() }
            }
        }
        observers.append(NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePace() }
        })
        updatePace()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// Drifts slowly while the window is in front. Otherwise it only draws when something changed.
    private func updatePace() {
        let now = Date()
        let visible = window?.occlusionState.contains(.visible) == true
        let drifts = !reduceMotion && window?.isMainWindow == true && !ProcessInfo.processInfo.isLowPowerModeEnabled
        let runs = visible && (drifts || state.isMoving(at: now))
        // Without the hills only the slow light moves.
        preferredFramesPerSecond = state.isMoving(at: now) ? 60 : state.foot > 0 ? 30 : 10
        if isPaused == runs {
            isPaused = !runs
            enableSetNeedsDisplay = !runs
            lastFrame = now
        }
        // While paused, or between slow frames, scrolling still has to stay attached to the content. Also when the
        // window counts as covered: that can be late, and would leave the picture of the page before.
        runs ? draw() : (needsDisplay = true)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = Date()
        let step = min(0.1, now.timeIntervalSince(lastFrame))
        lastFrame = now
        if !isPaused, !reduceMotion { time += step }
        if now < state.glideUntil, !reduceMotion {
            shownFoot += (state.foot - shownFoot) * min(1, step * 9)
        } else {
            shownFoot = state.foot
        }

        guard let queue, let pipeline, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let isDay = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua
        var uniforms = Uniforms(
            size: SIMD2(Float(drawableSize.width), Float(drawableSize.height)),
            scale: Float(drawableSize.width / max(1, bounds.width)),
            start: Float(state.start),
            foot: Float(shownFoot),
            time: Float(time),
            pointed: Float(state.pointed ?? -1),
            day: isDay ? 1 : 0,
            people: Float(min(VoiceMap.maxPeople, max(3, state.map.people.count))),
            sidebar: hasSidebar ? 1 : 0
        )
        let voices = state.currentVoices(at: now)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentBytes(voices, length: MemoryLayout<SIMD4<Float>>.stride * voices.count, index: 1)
        let palette = (isDay ? DesignTokens.voices : DesignTokens.darkVoices).map { SIMD4(Float($0.red), Float($0.green), Float($0.blue), 1) }
        encoder.setFragmentBytes(palette, length: MemoryLayout<SIMD4<Float>>.stride * palette.count, index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
        // Slow down after a transition.
        if !isPaused, preferredFramesPerSecond == 60, !state.isMoving(at: now) {
            DispatchQueue.main.async { [weak self] in self?.updatePace() }
        }
    }

    /// x is time, each colour is a person, height is loudness.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Uniforms { float2 size; float scale, start, foot, time, pointed, day, people, sidebar; };

    vertex float4 cover(uint id [[vertex_id]]) {
        return float4(id == 1 ? 3 : -1, id == 2 ? 3 : -1, 0, 1);
    }
    static float grain(float2 p) { return fract(sin(dot(p, float2(12.98, 78.23))) * 43758.5); }
    static float4 voicesAt(constant float4 *voices, float x) {
        float at = clamp(x, 0.0, 1.0) * 255;
        int i = min(int(at), 254);
        return mix(voices[i], voices[i + 1], at - i);
    }

    fragment float4 landscape(float4 position [[position]], constant Uniforms &u [[buffer(0)]],
                              constant float4 *voices [[buffer(1)]], constant float4 *palette [[buffer(2)]]) {
        const float hero = 330;
        bool day = u.day > 0.5;
        float2 p = position.xy / u.scale;
        float3 ground = day ? float3(.984, .980, .996) : float3(.027, .086, .075);
        // Slow light in the ground, so the glass on top always has colour to show.
        float2 at = position.xy / u.size.x;
        float tall = u.size.y / u.size.x;
        for (int i = 0; i < 3; i++) {
            float2 middle = float2(.5 + .5 * sin(u.time * .07 + i * 2.1), tall * (.42 + .28 * i) + .08 * cos(u.time * .09 + i * 1.7));
            float glow = exp(-dot(at - middle, at - middle) * (day ? 7.0 : 13.0));
            ground = mix(ground, palette[i].rgb, glow * (day ? .26 : .30));
        }
        float v = (u.foot - p.y) / hero; // 0 where the ridges end, 1 at the top
        // Under the sidebar the art is out of focus and richer, as if seen through thick glass.
        // Doing it here keeps the colour that the system's glass greys out.
        bool blurred = u.sidebar > .5 && p.x > \(Int(SidebarView.inset)) && p.x < \(Int(SidebarView.contentStart)) && p.y > \(Int(SidebarView.inset));
        // Also behind the list, and paler there, so the hills start where the meeting does.
        float list = u.sidebar > .5 && p.x >= \(Int(SidebarView.contentStart)) && p.x < u.start ? smoothstep(0.0, 38.0, p.x - \(Int(SidebarView.contentStart))) : 0;
        bool behindList = u.sidebar > .5 && p.x >= \(Int(SidebarView.contentStart)) && p.x < u.start;
        float soft = blurred || behindList ? 34 : 0;
        if (v <= .13) return float4(ground + (grain(position.xy) - .5) / 160, 1);

        float width = max(1.0, u.size.x / u.scale - u.start);
        float x = fabs((p.x - u.start) / width);
        x = 1 - fabs(1 - fmod(x, 2.0));

        float3 c = day ? mix(float3(.93, .90, 1), float3(.78, .72, .98), clamp(v, 0.0, 1.0))
                       : mix(float3(.05, .21, .19), float3(.10, .08, .21), clamp(v * 1.1, 0.0, 1.0));
        float2 sun = float2(x - .68, (v - .58) * hero / width);
        c += (day ? float3(.12, .10, .02) : float3(.26, .22, .42)) * exp(-dot(sun, sun) * 9);

        for (int j = 0; j < 9; j++) {
            float f = j / 8.0;
            int who = j % int(u.people);
            float spread = .006 + f * .030 + (blurred || behindList ? .03 : 0), centre = x + sin(f * 19) * .014;
            float loud = 0; // near ridges are broad, far ones carry the detail
            for (int q = -2; q <= 2; q++)
                loud += voicesAt(voices, centre + q * spread)[who] * (q == 0 ? .36 : abs(q) == 1 ? .22 : .10);
            float drift = .040 * sin(x * (4 + f * 5) + u.time * (.16 + f * .10) + f * 11)
                        + .014 * sin(x * 17 + u.time * .22 + f * 23);
            float edge = mix(.46, -.02, f) + drift + loud * mix(.56, .30, f) * (.82 + .18 * sin(f * 31));
            float d = edge - v, inside = smoothstep(-soft / hero, (soft + 1.6) / hero, d);
            if (inside <= 0) continue;
            float3 voice = palette[who].rgb;
            float lit = u.pointed < 0 ? 1 : mix(.42, 1.25, smoothstep(.004, -.004, x - u.pointed));
            float fall = exp(-max(d, 0.0) * mix(2.4, 4.4, f));
            float3 body = day ? mix(ground, voice, fall * .62 * lit) : mix(ground, voice * mix(.80, 1.0, f), fall * .86 * lit);
            c = mix(c, body, inside * mix(.55, .84, f));
            float rim = blurred || behindList ? 0 : inside * exp(-max(d, 0.0) * hero * .30);
            c = day ? mix(c, float3(1), rim * .75) : c + mix(voice, float3(1), .45) * rim * .62 * lit;
            if (!day) c += .045 * voice * inside * fall * sin(d * 42 + x * 8 + f * 7);
        }
        c = mix(ground, c, smoothstep(.13, .44, v)); // clear ground for the title
        if (blurred) c = clamp(mix(float3(dot(c, float3(.213, .715, .072))), c, 1 + .6 * smoothstep(.13, .44, v)), 0.0, 1.0);
        c = mix(c, ground, list * .72);
        return float4(c + (grain(position.xy) - .5) / 160, 1);
    }
    """
}
