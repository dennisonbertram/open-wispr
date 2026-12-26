import SwiftUI

// MARK: - Buttons

public enum PaperButtonRole: Sendable {
    case primary
    case secondary
    case danger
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

    @available(macOS 26.0, *)
    @ViewBuilder
    private var nativeGlassButton: some View {
        if role == .primary || role == .danger {
            Button(action: action) {
                nativeLabel
            }
            .buttonStyle(.glassProminent)
            .tint(prominentTint)
            .focused($isFocused)
            .overlay(glassCapsuleFocusRing)
        } else {
            Button(action: action) {
                nativeLabel
            }
            .buttonStyle(.glass)
            .focused($isFocused)
            .overlay(glassCapsuleFocusRing)
        }
    }

    private var nativeLabel: some View {
        label
            .font(EditorialPaper.label)
            .foregroundStyle(nativeForeground)
            .frame(maxWidth: expands ? .infinity : nil)
            .contentShape(Capsule())
    }

    private var nativeForeground: Color {
        switch role {
        case .primary, .danger: return EditorialPaper.onBrand
        case .secondary, .ghost: return EditorialPaper.textPrimary
        }
    }

    private var prominentTint: Color {
        switch role {
        case .danger: return EditorialPaper.accentDangerText
        case .primary, .secondary, .ghost: return EditorialPaper.brandTeal
        }
    }

    private var glassCapsuleFocusRing: some View {
        Capsule()
            .stroke(
                EditorialPaper.focusRing,
                lineWidth: isFocused ? GlassDesign.focusRingWidth : 0
            )
            .padding(-GlassDesign.focusRingOffset)
            .allowsHitTesting(false)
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
            .foregroundStyle(foreground)
            .frame(maxWidth: expands ? .infinity : nil)
            .padding(.horizontal, role == .ghost ? 10 : 14)
            .padding(.vertical, 8)
            .background {
                ZStack {
                    if reduceTransparency {
                        Capsule().fill(solidBackground)
                    } else {
                        Capsule().fill(.regularMaterial)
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

    private var foreground: Color {
        switch role {
        case .primary: return EditorialPaper.onBrand
        case .secondary, .ghost: return EditorialPaper.textPrimary
        case .danger: return EditorialPaper.accentDangerText
        }
    }

    private var fallbackTint: Color {
        switch role {
        case .primary: return EditorialPaper.brandTeal.opacity(0.86)
        case .secondary: return EditorialPaper.controlSurfaceTint
        case .danger: return EditorialPaper.accentDangerText.opacity(0.16)
        case .ghost: return .clear
        }
    }

    private var solidBackground: Color {
        switch role {
        case .primary: return EditorialPaper.brandTeal
        case .secondary: return EditorialPaper.bgSurface
        case .danger: return EditorialPaper.accentDangerTint
        case .ghost: return .clear
        }
    }

    private var shadowColor: Color {
        switch role {
        case .primary: return EditorialPaper.brandTeal.opacity(0.28)
        case .danger: return EditorialPaper.accentDangerText.opacity(0.20)
        case .secondary: return EditorialPaper.glassShadow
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

/// Single-line text field with a translucent material fill, visible control
/// boundary (`EditorialPaper.borderControl`, >= 3:1) and brand-teal focus ring.
public struct PaperTextField: View {
    private let placeholder: String
    @Binding private var text: String
    private let onSubmit: () -> Void
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    public init(placeholder: String, text: Binding<String>, onSubmit: @escaping () -> Void = {}) {
        self.placeholder = placeholder
        self._text = text
        self.onSubmit = onSubmit
    }

    private var fieldShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: GlassDesign.controlRadius, style: .continuous)
    }

    private var increaseContrast: Bool { colorSchemeContrast == .increased }

    public var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(EditorialPaper.textMuted))
            .textFieldStyle(.plain)
            .font(EditorialPaper.body)
            .foregroundStyle(EditorialPaper.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                ZStack {
                    if reduceTransparency {
                        fieldShape.fill(EditorialPaper.bgSurface)
                    } else {
                        fieldShape.fill(.regularMaterial)
                        fieldShape.fill(EditorialPaper.controlSurfaceTint)
                    }
                }
            }
            .overlay {
                fieldShape.strokeBorder(
                    isFocused ? EditorialPaper.brandTeal : EditorialPaper.borderControl,
                    lineWidth: isFocused ? 2 : (increaseContrast ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth)
                )
            }
            .overlay {
                RoundedRectangle(cornerRadius: GlassDesign.controlRadius + 2, style: .continuous)
                    .stroke(
                        EditorialPaper.focusRing,
                        lineWidth: isFocused ? GlassDesign.focusRingWidth : 0
                    )
                    .padding(-GlassDesign.focusRingOffset)
                    .allowsHitTesting(false)
            }
            .shadow(
                color: EditorialPaper.glassShadow.opacity(isFocused ? 0 : 0.5),
                radius: 4,
                x: 0,
                y: 1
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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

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
        .padding(.horizontal, GlassDesign.pillHorizontalPadding)
        .padding(.vertical, GlassDesign.pillVerticalPadding)
        .background {
            ZStack {
                if reduceTransparency {
                    Capsule().fill(status.backgroundColor)
                } else {
                    Capsule().fill(.regularMaterial)
                    Capsule().fill(status.backgroundColor.opacity(0.65))
                }
            }
        }
        .overlay {
            Capsule().strokeBorder(
                GlassDesign.specularBorder(increaseContrast: colorSchemeContrast == .increased),
                lineWidth: colorSchemeContrast == .increased ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth
            )
        }
        .overlay {
            Capsule().strokeBorder(status.foregroundColor.opacity(0.20), lineWidth: GlassDesign.borderWidth)
        }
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

/// Content-layer card surface (translucent material, specular rim, soft shadow).
public struct PaperCardModifier: ViewModifier {
    private let cornerRadius: CGFloat

    public init(cornerRadius: CGFloat = GlassDesign.cardRadius) {
        self.cornerRadius = cornerRadius
    }

    public func body(content: Content) -> some View {
        content.glassContentSurface(cornerRadius: cornerRadius)
    }
}

public extension View {
    func paperCard() -> some View {
        modifier(PaperCardModifier())
    }

    /// Alias for the content-layer glass material card surface.
    func glassCard(cornerRadius: CGFloat = GlassDesign.cardRadius) -> some View {
        glassContentSurface(cornerRadius: cornerRadius)
    }
}

/// Platform badge used on meeting rows and detail headers.
public struct PlatformBadge: View {
    private let platform: MeetingPlatform
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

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
        .background {
            ZStack {
                if reduceTransparency {
                    Capsule().fill(EditorialPaper.bgSubtle)
                } else {
                    Capsule().fill(.regularMaterial)
                    Capsule().fill(EditorialPaper.bgSubtle.opacity(0.55))
                }
            }
        }
        .overlay {
            Capsule().strokeBorder(
                GlassDesign.specularBorder(increaseContrast: colorSchemeContrast == .increased),
                lineWidth: colorSchemeContrast == .increased ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth
            )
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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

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
            .background {
                ZStack {
                    if reduceTransparency {
                        Capsule().fill(background)
                    } else {
                        Capsule().fill(.regularMaterial)
                        Capsule().fill(background.opacity(0.65))
                    }
                }
            }
            .overlay {
                Capsule().strokeBorder(
                    GlassDesign.specularBorder(increaseContrast: colorSchemeContrast == .increased),
                    lineWidth: colorSchemeContrast == .increased ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth
                )
            }
            .overlay {
                Capsule().strokeBorder(color.opacity(0.18), lineWidth: GlassDesign.borderWidth)
            }
            .accessibilityLabel("Permission health: \(status.badgeText)")
    }
}

// MARK: - Guidance callout

/// Translucent amber-tinted callout that renders structured, numbered guidance
/// steps (used for the macOS 27.3+ “Choose Apps” limited-permission state).
public struct GuidanceStepsCallout: View {
    private let heading: String
    private let steps: [ControlPermissionStep]
    private let accessibilityText: String
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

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

    private var calloutShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: GlassDesign.calloutRadius, style: .continuous)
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
        .background {
            ZStack {
                if reduceTransparency {
                    calloutShape.fill(EditorialPaper.accentAmberTint)
                } else {
                    calloutShape.fill(.regularMaterial)
                    calloutShape.fill(EditorialPaper.accentAmberTint.opacity(0.55))
                }
            }
        }
        .overlay {
            calloutShape.strokeBorder(
                GlassDesign.specularBorder(increaseContrast: colorSchemeContrast == .increased),
                lineWidth: colorSchemeContrast == .increased ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth
            )
        }
        .overlay {
            calloutShape.strokeBorder(EditorialPaper.accentAmber.opacity(0.28), lineWidth: GlassDesign.borderWidth)
        }
        .compositingGroup()
        .shadow(color: EditorialPaper.glassShadow.opacity(0.55), radius: 10, x: 0, y: 4)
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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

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

    private var iconShape: Circle { Circle() }

    public var body: some View {
        VStack(spacing: 12) {
            ZStack {
                if reduceTransparency {
                    iconShape.fill(EditorialPaper.brandTealTint)
                } else {
                    iconShape.fill(.regularMaterial)
                    iconShape.fill(EditorialPaper.brandTealTint.opacity(0.55))
                }
                Image(systemName: symbol)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(EditorialPaper.brandTeal)
            }
            .frame(width: 64, height: 64)
            .overlay {
                iconShape.strokeBorder(
                    GlassDesign.specularBorder(increaseContrast: colorSchemeContrast == .increased),
                    lineWidth: colorSchemeContrast == .increased ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth
                )
            }
            .shadow(color: EditorialPaper.glassShadow.opacity(0.6), radius: 10, x: 0, y: 4)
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
