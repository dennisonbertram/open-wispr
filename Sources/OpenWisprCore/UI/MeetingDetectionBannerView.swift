import SwiftUI

/// `VIEW-02` — Meeting Detection Banner (340 px warm-surface card, top-right, 10 s countdown).
public struct MeetingDetectionBannerView: View {
    private let candidate: MeetingCandidate?
    private let countdownRemainingMs: Int64
    private let countdownDurationMs: Int64
    private let onStart: () -> Void
    private let onCopyNotice: () -> Void
    private let onIgnoreApp: () -> Void
    private let onDismiss: () -> Void

    public init(
        candidate: MeetingCandidate?,
        countdownRemainingMs: Int64,
        countdownDurationMs: Int64,
        onStart: @escaping () -> Void,
        onCopyNotice: @escaping () -> Void,
        onIgnoreApp: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.candidate = candidate
        self.countdownRemainingMs = countdownRemainingMs
        self.countdownDurationMs = countdownDurationMs
        self.onStart = onStart
        self.onCopyNotice = onCopyNotice
        self.onIgnoreApp = onIgnoreApp
        self.onDismiss = onDismiss
    }

    public var body: some View {
        if let candidate {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    PlatformBadge(platform: candidate.platform)
                    Text("Meeting detected in \(candidate.displayName)")
                        .font(EditorialPaper.caption)
                        .foregroundStyle(EditorialPaper.textSecondary)
                    Spacer(minLength: 4)
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(EditorialPaper.textSecondary)
                            .padding(4)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss meeting detection")
                }
                Text(candidate.title)
                    .font(EditorialPaper.sectionHeading)
                    .foregroundStyle(EditorialPaper.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 4) {
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(EditorialPaper.accentAmber.opacity(0.22))
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [EditorialPaper.accentAmber, EditorialPaper.accentCoral],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: geometry.size.width * fraction)
                        }
                    }
                    .frame(height: 6)
                    .accessibilityHidden(true)
                    Text("Starts in \(secondsRemaining)s — or start now")
                        .font(EditorialPaper.timestamp)
                        .foregroundStyle(EditorialPaper.textSecondary)
                        .accessibilityLabel("Auto-start countdown: \(secondsRemaining) seconds remaining")
                }

                HStack(spacing: 8) {
                    PaperButton("Start Transcribing", systemImage: "waveform", role: .primary, action: onStart)
                    PaperButton("Copy Notice", systemImage: "doc.on.doc", role: .secondary, action: onCopyNotice)
                }
                HStack(spacing: 8) {
                    PaperButton("Ignore App", systemImage: "hand.raised", role: .ghost, action: onIgnoreApp)
                    Spacer(minLength: 0)
                }
            }
            .padding(14)
            .frame(width: 340, alignment: .leading)
            .background(
                GlassChromeBackground(
                    cornerRadius: GlassDesign.cardRadius,
                    tint: EditorialPaper.accentAmber.opacity(0.20),
                    interactive: false
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: GlassDesign.cardRadius, style: .continuous)
                    .strokeBorder(EditorialPaper.accentAmber.opacity(0.30), lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .shadow(color: EditorialPaper.floatingShadow, radius: 15, x: 0, y: 10)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Meeting detected in \(candidate.displayName): \(candidate.title)")
        } else {
            Color.clear
        }
    }

    private var fraction: Double {
        guard countdownDurationMs > 0 else { return 0 }
        return min(1, max(0, Double(countdownRemainingMs) / Double(countdownDurationMs)))
    }

    private var secondsRemaining: Int {
        Int((max(0, countdownRemainingMs) + 999) / 1000)
    }
}
