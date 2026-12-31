import Observation
import OpenWisprKit
import SwiftUI

/// What the one landscape behind all screens shows. Changing screens reshapes the same hills.
@MainActor @Observable
final class LandscapeStage {
    private(set) var map = VoiceMap()
    /// How far the front screen is scrolled. The hills leave together with its title.
    var scroll: [String: CGFloat] = [:]
    @ObservationIgnored private var previous = VoiceMap().voices
    @ObservationIgnored private var shownAt = Date.distantPast
    @ObservationIgnored private var voice: Float = 0

    /// Distance from the top of the screen to where the hills end, and the clear space above a title.
    static let horizon: CGFloat = 268
    /// While recording, the hills are the screen.
    static let tallHorizon: CGFloat = 440
    static let titleSpace: CGFloat = 146

    var shift: CGFloat { max(0, scroll.values.max() ?? 0) }

    var isTall = false { didSet { if isTall != oldValue { (tallFrom, tallAt) = (Self.eased(tallAt, tallFrom, oldValue), .now) } } }
    @ObservationIgnored private var tallFrom: CGFloat = 0
    @ObservationIgnored private var tallAt = Date.distantPast

    private static func eased(_ since: Date, _ from: CGFloat, _ isTall: Bool, _ now: Date = .now) -> CGFloat {
        let part = min(1, max(0, now.timeIntervalSince(since) / 1.1))
        return from + ((isTall ? 1 : 0) - from) * (1 - pow(1 - part, 3))
    }

    func horizon(at now: Date, still: Bool) -> CGFloat {
        let tall = still ? (isTall ? 1 : 0) : Self.eased(tallAt, tallFrom, isTall, now)
        return Self.horizon + (Self.tallHorizon - Self.horizon) * tall - shift
    }

    func show(_ next: VoiceMap) {
        guard next != map else { return }
        previous = voices(at: .now)
        shownAt = .now
        map = next
    }

    func voices(at now: Date) -> [SIMD4<Float>] {
        let progress = Float(now.timeIntervalSince(shownAt) / 1.1)
        guard progress < 1 else { return map.voices }
        let mix = 1 - pow(1 - max(0, progress), 3)
        return zip(previous, map.voices).map { $0 + ($1 - $0) * mix }
    }

    /// Rises quickly with speech and settles slowly.
    func smoothed(_ level: Float) -> Float {
        voice += (level - voice) * (level > voice ? 0.35 : 0.08)
        return voice
    }
}

struct LandscapeBackdrop: View {
    let stage: LandscapeStage
    let model: AppModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let still = reduceMotion || phase != .active || ProcessInfo.processInfo.isLowPowerModeEnabled
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { context in
            let time = still ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000)
            let voices = (still ? stage.map.voices : stage.voices(at: context.date)).flatMap { [$0.x, $0.y, $0.z, $0.w] }
            let voice = stage.smoothed(model.loudness)
            let horizon = stage.horizon(at: context.date, still: still)
            let people = Float(min(VoiceMap.maxPeople, max(3, stage.map.people.count)))
            Rectangle().visualEffect { [scheme] content, proxy in
                content.colorEffect(ShaderLibrary.landscape(
                    .float2(proxy.size), .float(horizon), .float(time), .float(voice),
                    .float(scheme == .dark ? 0 : 1), .float(people), .floatArray(voices),
                    .floatArray(Theme.voices(scheme).flatMap { $0 })
                ))
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// The small voice line in a meeting row. It grows out of the middle when it appears.
struct VoiceLine: View {
    let map: VoiceMap
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isGrown = false

    var body: some View {
        Canvas { context, size in
            let count = Int(size.width / 5)
            guard count > 0 else { return }
            for bar in 0..<count {
                let voice = map.voices[min(VoiceMap.steps - 1, bar * VoiceMap.steps / count)]
                let who = (0..<4).max { voice[$0] < voice[$1] } ?? 0
                let height = max(2.5, CGFloat(min(1, voice[who])) * size.height)
                let rect = CGRect(x: CGFloat(bar) * 5, y: (size.height - height) / 2, width: 2.5, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.25), with: .color(Theme.voice(who, scheme)))
            }
        }
        .frame(height: 24)
        .scaleEffect(y: isGrown || reduceMotion ? 1 : 0.1)
        .onAppear { withAnimation(.spring(duration: 0.8, bounce: 0.35).delay(0.15)) { isGrown = true } }
        .accessibilityHidden(true)
    }
}
