import SwiftUI

/// SwiftUI content of the jet-black Flow Bar capsule (`VIEW-02`).
public struct FlowBarView: View {
    public let state: FlowBarState

    public init(state: FlowBarState) {
        self.state = state
    }

    public var body: some View {
        Group {
            switch state {
            case .hidden:
                Color.clear
            case .idle:
                pillGlass
                    .frame(width: 56, height: 8)
            case let .listening(levels):
                listeningPill(levels: levels)
            case .warming:
                HStack(spacing: 8) {
                    PulsingDot()
                    Text("Warming model…")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.pillText)
                }
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(pillBackground)
            case .processing:
                HStack(spacing: 8) {
                    TypingDots()
                    Text("Cleaning…")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.pillText)
                }
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(pillBackground)
            case .midMeetingPaused:
                HStack(spacing: 10) {
                    WaveformBars(levels: [], barCount: 7)
                    Text("Meeting mic paused")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.pillText)
                }
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(pillBackground)
            case let .toast(message):
                Text(message)
                    .font(EditorialPaper.label)
                    .foregroundStyle(EditorialPaper.pillText)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: 340, minHeight: 36)
                    .background(pillBackground)
            case let .error(message):
                HStack(spacing: 8) {
                    Circle()
                        .fill(EditorialPaper.accentCoral)
                        .frame(width: 7, height: 7)
                    Text(message)
                        .font(EditorialPaper.label)
                        .foregroundStyle(EditorialPaper.pillText)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: 340, minHeight: 36)
                .background(pillBackground)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.accessibilityLabel)
    }

    private func listeningPill(levels: [CGFloat]) -> some View {
        HStack(spacing: 10) {
            WaveformBars(levels: levels, barCount: 9)
            Text("fn")
                .font(EditorialPaper.timestamp)
                .foregroundStyle(EditorialPaper.pillText)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.white.opacity(0.14))
                )
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(pillBackground)
    }

    /// Dark-tinted Liquid Glass pill body. The translucent dark scrim keeps
    /// `pillText` high-contrast in both light and dark appearances (and with
    /// Reduce Transparency) while the glass rim/highlight stays visible.
    private var pillGlass: some View {
        ZStack {
            GlassChromeBackground(capsuleTint: EditorialPaper.pillBg.opacity(0.65), interactive: false)
            Capsule()
                .fill(EditorialPaper.pillBg.opacity(0.62))
            Capsule()
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        }
    }

    private var pillBackground: some View {
        pillGlass
            .shadow(color: EditorialPaper.floatingShadow, radius: 15, x: 0, y: 10)
    }
}

/// 9-bar audio-reactive waveform. When `levels` is empty or all zero, a calm
/// deterministic animation runs so the pill still feels alive.
public struct WaveformBars: View {
    public let levels: [CGFloat]
    public let barCount: Int

    public init(levels: [CGFloat], barCount: Int = 9) {
        self.levels = levels
        self.barCount = barCount
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 3) {
                ForEach(0..<barCount, id: \.self) { index in
                    Capsule()
                        .fill(EditorialPaper.pillText)
                        .frame(width: 3, height: height(for: index, time: time))
                }
            }
            .frame(height: 22, alignment: .center)
        }
        .accessibilityHidden(true)
    }

    private func height(for index: Int, time: TimeInterval) -> CGFloat {
        if levels.count == barCount, levels.contains(where: { $0 > 0.01 }) {
            let level = max(0, min(1, levels[index]))
            return 4 + level * 18
        }
        let phase = time * 5.2 + Double(index) * 0.85
        let wave = abs(sin(phase)) * 0.65 + abs(sin(phase * 0.53 + 1.1)) * 0.35
        return 5 + CGFloat(wave) * 15
    }
}

struct PulsingDot: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let opacity = 0.35 + 0.65 * (0.5 + 0.5 * sin(t * 4.0))
            Circle()
                .fill(EditorialPaper.accentCoral)
                .frame(width: 7, height: 7)
                .opacity(opacity)
        }
        .frame(width: 7, height: 7)
        .accessibilityHidden(true)
    }
}

struct TypingDots: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { index in
                    let phase = t * 5.0 - Double(index) * 0.6
                    let opacity = 0.3 + 0.7 * (0.5 + 0.5 * sin(phase))
                    Circle()
                        .fill(EditorialPaper.pillText)
                        .frame(width: 4, height: 4)
                        .opacity(opacity)
                }
            }
        }
        .frame(width: 18, height: 8)
        .accessibilityHidden(true)
    }
}
