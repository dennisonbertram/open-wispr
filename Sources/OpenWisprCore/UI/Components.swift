import SwiftUI

// MARK: - Buttons

public enum PaperButtonRole: Sendable {
    case primary
    case secondary
    /// Filled destructive action: stop recording, final confirmation.
    case danger
    /// Destructive action at rest (Delete, Remove): neutral glass, red label.
    case dangerQuiet
    case ghost
}

/// Liquid Glass button with an explicit `2px` brand-teal keyboard focus ring
/// (REQ-020). Uses native `.buttonStyle(.glass)` / `.glassProminent` on
/// macOS 26+, and a translucent material capsule fallback on macOS 14–15.
/// Use instead of raw `Button` for all interactive controls.
public struct PaperButton<Label: View>: View {
    private let role: PaperButtonRole
    private let action: () -> Void
    private let label: Label
    private let expands: Bool
    @FocusState private var isFocused: Bool
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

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
        Group {
            if #available(macOS 26.0, *) {
                nativeGlassButton
            } else {
                legacyGlassButton
            }
        }
        .accessibilityAddTraits(.isButton)
    }

    // MARK: macOS 26+ native Liquid Glass

    /// The system styles own material, specular edge, hover, press and disabled
    /// rendering; only shape, size, tint and label are set here.
    @available(macOS 26.0, *)
    @ViewBuilder
    private var nativeGlassButton: some View {
        let button = Button(role: role.isDestructive ? .destructive : nil, action: action) {
            label
                .font(EditorialPaper.label)
                .foregroundStyle(nativeLabelColor)
                .lineLimit(1)
                .fixedSize(horizontal: !expands, vertical: false)
                .frame(maxWidth: expands ? .infinity : nil)
        }
        Group {
            switch role {
            case .primary:
                button.buttonStyle(.glassProminent).tint(EditorialPaper.brandTeal)
            case .danger:
                button.buttonStyle(.glassProminent).tint(EditorialPaper.accentDangerText)
            case .secondary, .dangerQuiet:
                button.buttonStyle(.glass)
            case .ghost:
                button.buttonStyle(GhostButtonStyle(isHovering: isHovering))
                    .onHover { isHovering = $0 }
            }
        }
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .focusEffectDisabled()
        .focused($isFocused)
        .glassCapsuleFocusRing(isFocused)
    }

    /// `.glassProminent` drops its tint in inactive windows, so on-tint ink would
    /// be unreadable there.
    private var nativeLabelColor: Color {
        guard isEnabled else { return EditorialPaper.textMuted }
        let isProminent = role == .primary || role == .danger
        return isProminent && !appearsActive ? EditorialPaper.textPrimary : role.labelColor
    }

    // MARK: macOS 14–15 material fallback

    private var legacyGlassButton: some View {
        Button(action: action) {
            label
        }
        .buttonStyle(
            LegacyGlassButtonStyle(
                role: role,
                expands: expands,
                isHovering: isHovering,
                isFocused: isFocused,
                reduceTransparency: reduceTransparency,
                increaseContrast: colorSchemeContrast == .increased
            )
        )
        .focused($isFocused)
        .onHover { hovering in
            withAnimation(.easeOut(duration: GlassDesign.animationDuration)) {
                isHovering = hovering
            }
        }
    }
}

private extension PaperButtonRole {
    var isDestructive: Bool { self == .danger || self == .dangerQuiet }

    var labelColor: Color {
        switch self {
        case .primary, .danger: return EditorialPaper.onBrand
        case .secondary, .ghost: return EditorialPaper.textPrimary
        case .dangerQuiet: return EditorialPaper.accentDangerText
        }
    }
}

/// Borderless text button with a hover/press wash, matching native toolbar text buttons.
private struct GhostButtonStyle: ButtonStyle {
    let isHovering: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
            .background(Capsule().fill(EditorialPaper.textPrimary.opacity(configuration.isPressed ? 0.16 : (isHovering ? 0.08 : 0))))
            .contentShape(Capsule())
    }
}

private struct LegacyGlassButtonStyle: ButtonStyle {
    let role: PaperButtonRole
    let expands: Bool
    let isHovering: Bool
    let isFocused: Bool
    let reduceTransparency: Bool
    let increaseContrast: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(EditorialPaper.label)
            .foregroundStyle(role.labelColor)
            .frame(maxWidth: expands ? .infinity : nil)
            .padding(.horizontal, role == .ghost ? 10 : 14)
            .padding(.vertical, 8)
            .background {
                ZStack {
                    if reduceTransparency {
                        Capsule().fill(solidBackground)
                    } else {
                        if role != .ghost { Capsule().fill(.regularMaterial) }
                        Capsule().fill(fallbackTint)
                    }
                    if isHovering && !configuration.isPressed {
                        Capsule().fill(EditorialPaper.glassHighlight.opacity(role == .ghost ? 0.10 : 0.08))
                    }
                }
            }
            .overlay(
                Capsule().strokeBorder(
                    GlassDesign.specularBorder(increaseContrast: increaseContrast),
                    lineWidth: increaseContrast ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth
                )
            )
            .overlay(
                Capsule()
                    .stroke(
                        EditorialPaper.focusRing,
                        lineWidth: isFocused ? GlassDesign.focusRingWidth : 0
                    )
                    .padding(-GlassDesign.focusRingOffset)
                    .allowsHitTesting(false)
            )
            .compositingGroup()
            .shadow(
                color: shadowColor,
                radius: configuration.isPressed ? 4 : 10,
                x: 0,
                y: configuration.isPressed ? 2 : 5
            )
            .scaleEffect(
                configuration.isPressed
                    ? GlassDesign.pressScale
                    : (isHovering ? GlassDesign.hoverScale : 1)
            )
            .animation(.easeOut(duration: GlassDesign.animationDuration), value: configuration.isPressed)
            .animation(.easeOut(duration: GlassDesign.animationDuration), value: isHovering)
            .contentShape(Capsule())
    }

    private var fallbackTint: Color {
        switch role {
        case .primary: return EditorialPaper.brandTeal.opacity(0.86)
        case .secondary, .dangerQuiet: return EditorialPaper.controlSurfaceTint
        case .danger: return EditorialPaper.accentDangerText.opacity(0.86)
        case .ghost: return .clear
        }
    }

    private var solidBackground: Color {
        switch role {
        case .primary: return EditorialPaper.brandTeal
        case .secondary, .dangerQuiet: return EditorialPaper.bgSurface
        case .danger: return EditorialPaper.accentDangerText
        case .ghost: return .clear
        }
    }

    private var shadowColor: Color {
        switch role {
        case .primary: return EditorialPaper.brandTeal.opacity(0.28)
        case .danger: return EditorialPaper.accentDangerText.opacity(0.20)
        case .secondary, .dangerQuiet: return EditorialPaper.glassShadow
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

// MARK: - Segmented control

/// Two-or-more way switch whose selection is a Liquid Glass thumb that morphs
/// between segments (`glassEffectID`) on macOS 26+.
struct GlassSegmentedControl<Value: Hashable>: View {
    let segments: [(value: Value, title: String)]
    @Binding var selection: Value
    @Namespace private var namespace

    var body: some View {
        GlassCluster(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(segments, id: \.value) { segment in
                    let isSelected = selection == segment.value
                    Button {
                        withAnimation(.snappy(duration: 0.25)) { selection = segment.value }
                    } label: {
                        Text(segment.title)
                            .font(EditorialPaper.label)
                            .foregroundStyle(isSelected ? EditorialPaper.textPrimary : EditorialPaper.textSecondary)
                            .padding(.horizontal, 16)
                            .frame(height: 26)
                            .contentShape(Capsule())
                            .modifier(GlassThumb(isSelected: isSelected, namespace: namespace))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(segment.title)
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                }
            }
        }
        .padding(2)
        .background(Capsule().fill(EditorialPaper.textPrimary.opacity(0.07)))
    }
}

private struct GlassThumb: ViewModifier {
    let isSelected: Bool
    let namespace: Namespace.ID

    @ViewBuilder
    func body(content: Content) -> some View {
        if !isSelected {
            content
        } else if #available(macOS 26.0, *) {
            content.glassCapsuleChrome(interactive: true).glassEffectID("thumb", in: namespace)
        } else {
            content.glassCapsuleChrome()
        }
    }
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
        }
        .statusCapsule(status.foregroundColor)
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
            Image(systemName: Self.symbol(for: platform))
                .font(.system(size: 10.5, weight: .semibold))
            Text(platform.rawValue)
        }
        Group {
            if plain {
                label
                    .font(EditorialPaper.caption)
                    .foregroundStyle(EditorialPaper.textSecondary)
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
        case .unknown: return "Checking Permissions"
        case .ok: return "Permissions OK"
        case .reset: return "Permissions Needed"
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
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(EditorialPaper.brandTeal)
                .frame(width: 64, height: 64)
                .background(Circle().fill(EditorialPaper.brandTeal.opacity(0.14)))
                .accessibilityHidden(true)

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
