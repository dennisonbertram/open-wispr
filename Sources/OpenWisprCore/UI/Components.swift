import SwiftUI

// MARK: - Buttons

public enum PaperButtonRole: Sendable {
    case primary
    case secondary
    /// Stops a recording. Coral means recording and nothing else.
    case recording
    /// Filled destructive action: final confirmation.
    case danger
    /// Destructive action at rest (Delete, Remove): neutral button, red label.
    case dangerQuiet
    case ghost
}

/// Standard macOS button with the app's roles. The system draws the shape, focus
/// ring, hover, press, disabled and inactive-window states.
public struct PaperButton<Label: View>: View {
    private let role: PaperButtonRole
    private let action: () -> Void
    private let label: Label
    private let expands: Bool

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

    @ViewBuilder
    public var body: some View {
        let isDestructive = role == .danger || role == .dangerQuiet
        let button = Button(role: isDestructive ? .destructive : nil, action: action) {
            label
                .lineLimit(1)
                .fixedSize(horizontal: !expands, vertical: false)
                .frame(maxWidth: expands ? .infinity : nil)
        }
        Group {
        switch role {
        case .primary: button.buttonStyle(.borderedProminent).tint(EditorialPaper.brandFill)
        case .recording: button.buttonStyle(.borderedProminent).tint(EditorialPaper.recordingFill)
        case .danger: button.buttonStyle(.borderedProminent).tint(EditorialPaper.dangerFill)
        case .secondary: button.buttonStyle(.bordered)
        case .dangerQuiet: button.buttonStyle(.bordered).tint(EditorialPaper.accentDangerText).foregroundStyle(EditorialPaper.accentDangerText)
        case .ghost: button.buttonStyle(.borderless)
        }
        }
        // Same shape as the toolbar, tabs and search field, at every size.
        .buttonBorderShape(.capsule)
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
            }
            Text(title)
        }
    }
}

// MARK: - Text input

/// Recessed input well shared by plain and secure fields: translucent fill with a
/// hairline that becomes a full `EditorialPaper.borderControl` (>= 3:1) outline
/// with Increase Contrast or Reduce Transparency, and a single teal focus ring.
struct FieldWellModifier: ViewModifier {
    let isFocused: Bool
    let prompt: String
    let showsPrompt: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: GlassDesign.controlRadius, style: .continuous)
        let strongOutline = reduceTransparency || colorSchemeContrast == .increased
        content
            .textFieldStyle(.plain)
            .font(EditorialPaper.body)
            .foregroundStyle(EditorialPaper.textPrimary)
            .readablePrompt(prompt, isVisible: showsPrompt, font: EditorialPaper.body)
            .padding(.horizontal, 10)
            .frame(minHeight: 30)
            .background(shape.fill(reduceTransparency ? EditorialPaper.bgSurface : EditorialPaper.controlSurfaceTint))
            .overlay {
                shape.strokeBorder(
                    isFocused ? EditorialPaper.focusRing : EditorialPaper.borderControl.opacity(strongOutline ? 1 : 0.45),
                    lineWidth: isFocused ? GlassDesign.focusRingWidth : GlassDesign.borderWidth
                )
            }
    }
}

extension View {
    /// Field prompt drawn in our own ink: the native prompt is dimmed below
    /// readable contrast on glass and translucent fills.
    func readablePrompt(_ prompt: String, isVisible: Bool, font: Font) -> some View {
        background(alignment: .leading) {
            if isVisible {
                Text(prompt)
                    .font(font)
                    .foregroundStyle(EditorialPaper.textSecondary)
                    .lineLimit(1)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Single-line text field.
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
        TextField("", text: $text)
            .focused($isFocused)
            .modifier(FieldWellModifier(isFocused: isFocused, prompt: placeholder, showsPrompt: text.isEmpty))
            .onSubmit(onSubmit)
            .accessibilityLabel(placeholder)
    }

    /// Test/accessibility hook for programmatic focus (e.g. `⌘K` search focus).
    public func focusBinding() -> FocusState<Bool>.Binding { $isFocused }
}

// MARK: - Choice chip

/// Small selectable button for BYO providers and speaker suggestions.
struct FilterChip: View {
    let title: String
    var systemImage: String?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        PaperButton(title, systemImage: systemImage, role: isSelected ? .primary : .secondary, action: action)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Privacy Pill

public enum PrivacyStatus: Equatable, Sendable {
    /// No provider of the user's own in use.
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
            return "Runs on this Mac"
        case let .byo(summary, dictation):
            var parts: [String] = []
            if let summary { parts.append("Summaries: \(summary)") }
            if let dictation { parts.append("Dictation: \(dictation)") }
            if parts.isEmpty { return "Your own AI provider" }
            return parts.joined(separator: " · ")
        }
    }

    public var dotColor: Color {
        isLocalOnly ? EditorialPaper.brandTeal : EditorialPaper.accentAmber
    }

    public var foregroundColor: Color {
        isLocalOnly ? EditorialPaper.brandTeal : EditorialPaper.accentAmber
    }
}

/// Honest local-vs-BYO status pill used across `VIEW-03`, `VIEW-04`, `VIEW-06`.
public struct PrivacyPillView: View {
    private let status: PrivacyStatus
    private let plain: Bool

    /// `plain` leaves out the capsule, for use on a glass panel.
    public init(status: PrivacyStatus, plain: Bool = false) {
        self.status = status
        self.plain = plain
    }

    public var body: some View {
        Group {
            if plain {
                label.font(.system(size: 12, weight: .medium)).foregroundStyle(EditorialPaper.textSecondary)
            } else {
                label.statusCapsule(status.foregroundColor)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Privacy status: \(status.pillText)")
    }

    private var label: some View {
        HStack(spacing: plain ? 8 : 6) {
            Circle()
                .fill(status.dotColor)
                .frame(width: 7, height: 7)
            Text(status.pillText)
        }
    }
}

// MARK: - Cards & badges

public extension View {
    /// Content-layer card surface.
    func paperCard() -> some View {
        glassContentSurface()
    }
}

/// Platform badge used on meeting rows (`plain`) and detail headers.
public struct PlatformBadge: View {
    private let platform: MeetingPlatform
    private let plain: Bool

    public init(platform: MeetingPlatform, plain: Bool = false) {
        self.platform = platform
        self.plain = plain
    }

    public var body: some View {
        let label = HStack(spacing: 5) {
            if !plain {
                Image(systemName: Self.symbol(for: platform))
                    .font(.system(size: 10.5, weight: .semibold))
            }
            Text(platform.rawValue)
        }
        Group {
            if plain {
                label
                    .lineLimit(1)
                    .fixedSize()
            } else {
                label.statusCapsule(EditorialPaper.textPrimary)
            }
        }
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

/// Core permission health badge shown in the Menu Bar Popover and sidebar footer.
public enum TCCHealthStatus: Equatable, Sendable {
    case unknown
    case ok
    case reset(affected: [String])

    public var badgeText: String {
        switch self {
        case .unknown: return "Checking permissions"
        case .ok: return "Permissions OK"
        case .reset: return "Permissions needed"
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
        Text(status.badgeText)
            .statusCapsule(color)
            .accessibilityLabel("Permission health: \(status.badgeText)")
    }

    private var color: Color {
        switch status {
        case .ok: return EditorialPaper.brandTeal
        case .reset: return EditorialPaper.accentAmber
        case .unknown: return EditorialPaper.textPrimary
        }
    }
}

// MARK: - Disclosure row

/// Form row that shows or hides the rows after it. `DisclosureGroup` squeezes its
/// contents into one row on macOS, so they lose the form's spacing and separators.
struct DisclosureRow: View {
    let title: String
    @Binding var isExpanded: Bool

    var body: some View {
        Button { isExpanded.toggle() } label: {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
}

// MARK: - Recording status

/// Coral dot and elapsed time. The text stays in the primary colour so it is readable at small sizes.
struct RecordingStatus: View {
    let startedAt: Date?
    let now: Date

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(EditorialPaper.accentCoral).frame(width: 8, height: 8)
            Text(startedAt.map { "Recording \(DurationFormatter.clock(Int64(max(0, now.timeIntervalSince($0)) * 1000)))" } ?? "Recording")
                .monospacedDigit()
                .foregroundStyle(EditorialPaper.textPrimary)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Guidance callout

/// Amber-tinted callout that renders structured, numbered guidance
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
        .padding(GlassDesign.calloutPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassContentSurface(cornerRadius: GlassDesign.calloutRadius, tint: EditorialPaper.accentAmber)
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
    private let role: PaperButtonRole
    private let action: (() -> Void)?

    /// Pass `.primary` only when the window's toolbar has no filled button.
    public init(
        symbol: String,
        title: String,
        message: String,
        actionTitle: String? = nil,
        role: PaperButtonRole = .secondary,
        action: (() -> Void)? = nil
    ) {
        self.symbol = symbol
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.role = role
        self.action = action
    }

    public var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(message)
        } actions: {
            if let actionTitle, let action {
                PaperButton(actionTitle, role: role, action: action)
                    .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
