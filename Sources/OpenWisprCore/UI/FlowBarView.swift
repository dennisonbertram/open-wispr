import SwiftUI

/// SwiftUI content of the floating Liquid Glass Flow Bar capsule (`VIEW-02`).
public struct FlowBarView: View {
    public let state: FlowBarState

    private let openHistory: () -> Void

    public init(state: FlowBarState, openHistory: @escaping () -> Void = {}) {
        self.state = state
        self.openHistory = openHistory
    }

    public var body: some View {
        Group {
            switch state {
            case .hidden:
                Color.clear
            case .idle:
                Color.clear
                    .frame(width: 56, height: 8)
                    .glassCapsuleChrome(tint: EditorialPaper.overlayTint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .help("Open dictation history")
            case let .listening(levels):
                listeningPill(levels: levels)
            case .warming:
                HStack(spacing: 8) {
                    PulsingDot()
                    Text("Getting ready…")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textPrimary)
                }
                .padding(.horizontal, 14)
                .frame(height: 36)
                .glassCapsuleChrome(tint: EditorialPaper.overlayTint)
            case .processing:
                HStack(spacing: 8) {
                    TypingDots()
                    Text("Tidying up…")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textPrimary)
                }
                .padding(.horizontal, 14)
                .frame(height: 36)
                .glassCapsuleChrome(tint: EditorialPaper.overlayTint)
            case .midMeetingPaused:
                HStack(spacing: 10) {
                    WaveformBars(levels: [], barCount: 7)
                    Text("Private: meeting mic is off")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textPrimary)
                }
                .padding(.horizontal, 14)
                .frame(height: 36)
                .glassCapsuleChrome(tint: EditorialPaper.overlayTint)
            case let .toast(message):
                Text(message)
                    .font(EditorialPaper.label)
                    .foregroundStyle(EditorialPaper.textPrimary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: 340, minHeight: 36)
                    .glassCapsuleChrome(tint: EditorialPaper.overlayTint)
            case let .error(message):
                HStack(spacing: 8) {
                    Circle()
                        .fill(EditorialPaper.accentDangerText)
                        .frame(width: 7, height: 7)
                    Text(message)
                        .font(EditorialPaper.label)
                        .foregroundStyle(EditorialPaper.textPrimary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: 340, minHeight: 36)
                .glassCapsuleChrome(tint: EditorialPaper.overlayTint)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.accessibilityLabel)
        .accessibilityAddTraits(state.opensHistory ? .isButton : [])
        .accessibilityHint(state.opensHistory ? "Opens dictation history" : "")
        .accessibilityAction { if state.opensHistory { openHistory() } }
    }

    private func listeningPill(levels: [CGFloat]) -> some View {
        HStack(spacing: 10) {
            WaveformBars(levels: levels, barCount: 9)
            Text("fn")
                .font(EditorialPaper.timestamp)
                .foregroundStyle(EditorialPaper.textPrimary)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(EditorialPaper.textPrimary.opacity(0.14))
                )
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .glassCapsuleChrome(tint: EditorialPaper.overlayTint)
    }
}

/// 9-bar audio-reactive waveform. Bars thicken left to right, like the logo. When `levels` is empty or all zero, a calm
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
                        .fill(EditorialPaper.textPrimary)
                        .frame(width: 1.5 + 3 * CGFloat(index) / CGFloat(max(1, barCount - 1)), height: height(for: index, time: time))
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
                .fill(EditorialPaper.brandTeal)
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
                        .fill(EditorialPaper.textPrimary)
                        .frame(width: 4, height: 4)
                        .opacity(opacity)
                }
            }
        }
        .frame(width: 18, height: 8)
        .accessibilityHidden(true)
    }
}
