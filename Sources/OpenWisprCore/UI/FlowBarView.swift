import SwiftUI

/// SwiftUI content of the floating Liquid Glass Flow Bar capsule (`VIEW-02`).
public struct FlowBarView: View {
    public let state: FlowBarState

    private let levels: (Int) -> [CGFloat]
    private let openMenu: () -> Void

    /// `levels` returns the loudness of the last moments of speech, oldest first, one value per bar.
    public init(state: FlowBarState, levels: @escaping (Int) -> [CGFloat] = { _ in [] }, openMenu: @escaping () -> Void = {}) {
        self.state = state
        self.levels = levels
        self.openMenu = openMenu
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
                    .help("Paste a recent dictation or open OpenWispr")
            case .listening:
                // As many bars as the pill is wide, up to its round ends.
                WaveformBars(levels: levels, barCount: 29, height: 30)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .glassCapsuleChrome(tint: EditorialPaper.overlayTint)
            case .warming:
                HStack(spacing: 8) {
                    PulsingDot()
                    Text("Getting ready")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textPrimary)
                }
                .padding(.horizontal, 14)
                .frame(height: 36)
                .glassCapsuleChrome(tint: EditorialPaper.overlayTint)
            case .processing:
                HStack(spacing: 8) {
                    TypingDots()
                    Text("Tidying up")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textPrimary)
                }
                .padding(.horizontal, 14)
                .frame(height: 36)
                .glassCapsuleChrome(tint: EditorialPaper.overlayTint)
            case .midMeetingPaused:
                HStack(spacing: 10) {
                    WaveformBars(levels: levels, barCount: 7)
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
        .accessibilityAddTraits(state.opensMenu ? .isButton : [])
        .accessibilityHint(state.opensMenu ? "Shows recent dictations to paste, and opens OpenWispr" : "")
        .accessibilityAction { if state.opensMenu { openMenu() } }
    }
}

/// The microphone's live level, newest sound on the right. Bars thicken left to right, like the logo.
/// Silence is flat, so moving bars always mean the app hears something.
struct WaveformBars: View {
    let levels: (Int) -> [CGFloat]
    let barCount: Int
    var height: CGFloat = 22

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { _ in
            let current = levels(barCount)
            HStack(alignment: .center, spacing: 3) {
                ForEach(0..<barCount, id: \.self) { index in
                    Capsule()
                        .fill(EditorialPaper.textPrimary)
                        .frame(
                            width: 1.5 + 3 * CGFloat(index) / CGFloat(max(1, barCount - 1)),
                            height: 4 + (height - 4) * (index < current.count ? current[index] : 0)
                        )
                }
            }
            .frame(height: height, alignment: .center)
        }
        .accessibilityHidden(true)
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
