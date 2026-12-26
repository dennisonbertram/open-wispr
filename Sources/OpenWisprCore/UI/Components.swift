import SwiftUI

// MARK: - Buttons

public enum PaperButtonRole: Sendable {
    case primary
    case secondary
    case danger
    case ghost
}

/// Editorial Paper button with an explicit `2px solid #034F46` keyboard focus ring
/// (REQ-020). Use instead of raw `Button` for all interactive controls.
public struct PaperButton<Label: View>: View {
    private let role: PaperButtonRole
    private let action: () -> Void
    private let label: Label
    private let expands: Bool
    @FocusState private var isFocused: Bool

    public init(
        role: PaperButtonRole = .secondary,
        expands: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) {
        self.role = role
        self.action = action
        self.label = label()
        self.expands = expands
    }

    public var body: some View {
        Button(action: action) {
            label
                .font(EditorialPaper.label)
                .foregroundStyle(foreground)
                .frame(maxWidth: expands ? .infinity : nil)
                .padding(.horizontal, role == .ghost ? 8 : 12)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: EditorialPaper.radiusControl, style: .continuous)
                        .fill(background)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: EditorialPaper.radiusControl, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 1)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: EditorialPaper.radiusControl + 2, style: .continuous)
                        .stroke(EditorialPaper.focusRing, lineWidth: isFocused ? 2 : 0)
                        .padding(-3)
                )
                .contentShape(RoundedRectangle(cornerRadius: EditorialPaper.radiusControl, style: .continuous))
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .accessibilityAddTraits(.isButton)
    }

    private var foreground: Color {
        switch role {
        case .primary: return Color.white
        case .secondary, .ghost: return EditorialPaper.textPrimary
        case .danger: return EditorialPaper.accentDangerText
        }
    }

    private var background: Color {
        switch role {
        case .primary: return EditorialPaper.brandTeal
        case .secondary: return EditorialPaper.bgSurface
        case .danger: return EditorialPaper.accentDangerTint
        case .ghost: return .clear
        }
    }

    private var borderColor: Color {
        switch role {
        case .primary: return .clear
        case .secondary: return EditorialPaper.borderHairline
        case .danger: return EditorialPaper.accentDangerText.opacity(0.30)
        case .ghost: return .clear
        }
    }
}

public extension PaperButton where Label == PaperButtonLabel {
    init(
        _ title: String,
        systemImage: String? = nil,
        role: PaperButtonRole = .secondary,
        expands: Bool = false,
        action: @escaping () -> Void
    ) {
        self.init(role: role, expands: expands, action: action) {
            PaperButtonLabel(title: title, systemImage: systemImage)
        }
    }
}

public struct PaperButtonLabel: View {
    private let title: String
    private let systemImage: String?

    public init(title: String, systemImage: String? = nil) {
        self.title = title
        self.systemImage = systemImage
    }

    public var body: some View {
        HStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
            }
            Text(title)
        }
    }
}

// MARK: - Text input

/// Single-line text field matching Editorial Paper styling with a visible focus ring.
public struct PaperTextField: View {
    private let placeholder: String
    @Binding private var text: String
    private let onSubmit: () -> Void
    @FocusState private var isFocused: Bool

    public init(placeholder: String, text: Binding<String>, onSubmit: @escaping () -> Void = {}) {
        self.placeholder = placeholder
        self._text = text
        self.onSubmit = onSubmit
    }

    public var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(EditorialPaper.textMuted))
            .textFieldStyle(.plain)
            .font(EditorialPaper.body)
            .foregroundStyle(EditorialPaper.textPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: EditorialPaper.radiusControl, style: .continuous)
                    .fill(EditorialPaper.bgSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: EditorialPaper.radiusControl, style: .continuous)
                    .strokeBorder(
                        isFocused ? EditorialPaper.brandTeal : EditorialPaper.borderControl,
                        lineWidth: isFocused ? 2 : 1
                    )
            )
            .focused($isFocused)
            .onSubmit(onSubmit)
            .accessibilityLabel(placeholder)
    }

    /// Test/accessibility hook for programmatic focus (e.g. `⌘K` search focus).
    public func focusBinding() -> FocusState<Bool>.Binding { $isFocused }
}

// MARK: - Privacy Pill

public enum PrivacyStatus: Equatable, Sendable {
    /// BYO off: `"100% Local · 0 B cloud"`.
    case localOnly
    /// BYO active: honest provider label, never claims local.
    case byo(summaryProvider: String?, dictationProvider: String?)

    public var isLocalOnly: Bool {
        if case .localOnly = self { return true }
        return false
    }

    public var pillText: String {
        switch self {
        case .localOnly:
            return "100% Local · 0 B cloud"
        case let .byo(summary, dictation):
            var parts: [String] = []
            if let summary { parts.append("Summaries (\(summary))") }
            if let dictation { parts.append("Dictation (\(dictation))") }
            if parts.isEmpty { return "BYO Cloud" }
            return "BYO " + parts.joined(separator: " · ")
        }
    }

    public var dotColor: Color {
        isLocalOnly ? EditorialPaper.brandTeal : EditorialPaper.accentAmber
    }

    public var foregroundColor: Color {
        isLocalOnly ? EditorialPaper.brandTeal : EditorialPaper.accentAmber
    }

    public var backgroundColor: Color {
        isLocalOnly ? EditorialPaper.brandTealTint : EditorialPaper.accentAmberTint
    }
}

/// Honest local-vs-BYO status pill used across `VIEW-03`, `VIEW-04`, `VIEW-06`.
public struct PrivacyPillView: View {
    private let status: PrivacyStatus
    private let compact: Bool

    public init(status: PrivacyStatus, compact: Bool = false) {
        self.status = status
        self.compact = compact
    }

    public var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(status.dotColor)
                .frame(width: 7, height: 7)
            Text(compact ? compactText : status.pillText)
                .font(EditorialPaper.caption)
                .foregroundStyle(status.foregroundColor)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(status.backgroundColor))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Privacy status: \(status.pillText)")
    }

    private var compactText: String {
        switch status {
        case .localOnly: return "0 bytes cloud"
        case .byo: return status.pillText
        }
    }
}

// MARK: - Cards & badges

public struct PaperCardModifier: ViewModifier {
    public func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: EditorialPaper.radiusCard, style: .continuous)
                    .fill(EditorialPaper.bgSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: EditorialPaper.radiusCard, style: .continuous)
                    .strokeBorder(EditorialPaper.borderHairline, lineWidth: 1)
            )
    }
}

public extension View {
    func paperCard() -> some View {
        modifier(PaperCardModifier())
    }
}

/// Platform badge used on meeting rows and detail headers.
public struct PlatformBadge: View {
    private let platform: MeetingPlatform

    public init(platform: MeetingPlatform) {
        self.platform = platform
    }

    public var body: some View {
        HStack(spacing: 5) {
            Image(systemName: Self.symbol(for: platform))
                .font(.system(size: 10.5, weight: .semibold))
            Text(platform.rawValue)
                .font(EditorialPaper.caption)
        }
        .foregroundStyle(EditorialPaper.textSecondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(EditorialPaper.bgSubtle))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Platform: \(platform.rawValue)")
    }

    static func symbol(for platform: MeetingPlatform) -> String {
        switch platform {
        case .zoom: return "video.fill"
        case .googleMeet: return "video.circle.fill"
        case .slackHuddle: return "bubble.left.and.bubble.right.fill"
        case .manual: return "mic.fill"
        }
    }
}

/// `TCC OK` / `TCC Reset!` badge shown in the Menu Bar Popover and sidebar footer.
public enum TCCHealthStatus: Equatable, Sendable {
    case unknown
    case ok
    case reset(affected: [String])

    public var badgeText: String {
        switch self {
        case .unknown: return "TCC Not Checked"
        case .ok: return "TCC OK"
        case .reset: return "TCC Reset!"
        }
    }

    public var isHealthy: Bool {
        if case .ok = self { return true }
        return false
    }
}

public struct TCCHealthBadge: View {
    private let status: TCCHealthStatus

    public init(status: TCCHealthStatus) {
        self.status = status
    }

    public var body: some View {
        let color: Color = {
            switch status {
            case .ok: return EditorialPaper.brandTeal
            case .reset: return EditorialPaper.accentDangerText
            case .unknown: return EditorialPaper.textSecondary
            }
        }()
        let background: Color = {
            switch status {
            case .ok: return EditorialPaper.brandTealTint
            case .reset: return EditorialPaper.accentDangerTint
            case .unknown: return EditorialPaper.bgSubtle
            }
        }()
        Text(status.badgeText)
            .font(EditorialPaper.caption)
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(background))
            .accessibilityLabel("Permission health: \(status.badgeText)")
    }
}

// MARK: - Guidance callout

/// Tinted Editorial Paper callout that renders structured, numbered guidance
/// steps (used for the macOS 27.3+ “Choose Apps” limited-permission state).
public struct GuidanceStepsCallout: View {
    private let heading: String
    private let steps: [ControlPermissionStep]
    private let accessibilityText: String

    public init(
        heading: String = ControlPermission.guidanceHeading,
        steps: [ControlPermissionStep] = ControlPermission.guidanceSteps,
        accessibilityLabel: String? = nil
    ) {
        self.heading = heading
        self.steps = steps
        self.accessibilityText = accessibilityLabel
            ?? "\(heading): \(steps.map(\.text).joined(separator: " "))"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(heading)
                .font(EditorialPaper.label)
                .foregroundStyle(EditorialPaper.accentAmber)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(steps) { step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(step.id)")
                            .font(EditorialPaper.timestamp)
                            .foregroundStyle(EditorialPaper.accentAmber)
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(EditorialPaper.accentAmber.opacity(0.14)))
                            .accessibilityHidden(true)
                        Text(step.text)
                            .font(EditorialPaper.caption)
                            .foregroundStyle(EditorialPaper.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .padding(EditorialPaper.space12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: EditorialPaper.radiusControl, style: .continuous)
                .fill(EditorialPaper.accentAmberTint)
        )
        .overlay(
            RoundedRectangle(cornerRadius: EditorialPaper.radiusControl, style: .continuous)
                .strokeBorder(EditorialPaper.accentAmber.opacity(0.25), lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }
}

// MARK: - Empty state

public struct EmptyStateView: View {
    private let symbol: String
    private let title: String
    private let message: String
    private let actionTitle: String?
    private let action: (() -> Void)?

    public init(
        symbol: String,
        title: String,
        message: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.symbol = symbol
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(EditorialPaper.textMuted)
            Text(title)
                .font(EditorialPaper.sectionHeading)
                .foregroundStyle(EditorialPaper.textPrimary)
            Text(message)
                .font(EditorialPaper.body)
                .foregroundStyle(EditorialPaper.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                PaperButton(actionTitle, role: .primary, action: action)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }
}

// MARK: - Duration formatting

public enum DurationFormatter {
    /// `MM:SS` (or `H:MM:SS` past an hour) from milliseconds.
    public static func clock(_ milliseconds: Int64) -> String {
        let totalSeconds = max(0, milliseconds / 1000)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", Int(hours), Int(minutes), Int(seconds))
        }
        return String(format: "%02d:%02d", Int(minutes), Int(seconds))
    }

    /// Human-readable meeting length such as `"42m"`.
    public static func shortDuration(_ milliseconds: Int64) -> String {
        let totalMinutes = max(1, Int(milliseconds / 60000))
        if totalMinutes >= 60 {
            let h = totalMinutes / 60
            let m = totalMinutes % 60
            return m == 0 ? "\(h)h" : "\(h)h \(m)m"
        }
        return "\(totalMinutes)m"
    }

    /// Friendly date/time for meeting rows, e.g. `"Dec 25, 4:07 PM"`.
    public static func meetingTimestamp(_ epochMs: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(epochMs) / 1000)
        let formatter = DateFormatter()
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "'Today' h:mm a" : "MMM d, h:mm a"
        return formatter.string(from: date)
    }
}
