import AppKit
import SwiftUI

/// Pure RGB color used for deterministic WCAG 2.2 AA contrast verification.
public struct RGBColor: Equatable, Hashable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// Parses `#RRGGBB` (with or without `#`).
    public init?(hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let int = UInt32(value, radix: 16) else { return nil }
        self.red = Double((int >> 16) & 0xFF) / 255.0
        self.green = Double((int >> 8) & 0xFF) / 255.0
        self.blue = Double(int & 0xFF) / 255.0
    }

    /// WCAG 2.x relative luminance.
    public var relativeLuminance: Double {
        func linear(_ component: Double) -> Double {
            component <= 0.03928 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG 2.x contrast ratio between two opaque colors (1...21).
    public func contrastRatio(against other: RGBColor) -> Double {
        let a = relativeLuminance
        let b = other.relativeLuminance
        let lighter = max(a, b)
        let darker = min(a, b)
        return (lighter + 0.05) / (darker + 0.05)
    }

    public var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: 1)
    }

    public var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }
}

/// Editorial Paper design tokens (design.md). Hex values are the single source of truth.
public enum DesignTokens {
    // Surfaces
    public static let bgCanvas = RGBColor(hex: "#FAF9F5")!
    public static let bgSurface = RGBColor(hex: "#FFFFFF")!
    public static let bgSubtle = RGBColor(hex: "#F2F0E8")!
    public static let borderHairline = RGBColor(hex: "#E4E1D6")!
    /// Higher-contrast (>= 3:1) boundary token for input/control outlines (WCAG 1.4.11).
    public static let borderControl = RGBColor(hex: "#8A877D")!

    // Ink
    public static let textPrimary = RGBColor(hex: "#1A1A19")!
    public static let textSecondary = RGBColor(hex: "#57564F")!
    public static let textMuted = RGBColor(hex: "#6E6D64")!

    // Brand
    public static let brandTeal = RGBColor(hex: "#034F46")!
    public static let brandTealHover = RGBColor(hex: "#023B34")!
    public static let brandTealTint = RGBColor(hex: "#E6F2F0")!

    // Accents
    /// Recording only. Errors and destructive actions use `accentDangerText`.
    public static let accentCoral = RGBColor(hex: "#C84B28")!
    public static let accentDangerText = RGBColor(hex: "#B3202E")!
    public static let accentDangerTint = RGBColor(hex: "#FDEEE9")!
    public static let accentAmber = RGBColor(hex: "#9A6300")!
    public static let accentAmberTint = RGBColor(hex: "#FEF6E4")!
    public static let namedBg = RGBColor(hex: "#EEF1F8")!
    public static let namedFg = RGBColor(hex: "#2A3B6B")!

    // Flow Bar
    public static let pillBg = RGBColor(hex: "#141413")!
    public static let pillText = RGBColor(hex: "#FAF9F5")!

    // Radii & spacing
    public static let radiusCard: CGFloat = 12
    public static let radiusControl: CGFloat = 8
    public static let radiusCapsule: CGFloat = 999
    public static let space4: CGFloat = 4
    public static let space8: CGFloat = 8
    public static let space12: CGFloat = 12
    public static let space16: CGFloat = 16
    public static let space20: CGFloat = 20
    public static let space24: CGFloat = 24
    public static let space32: CGFloat = 32

    /// Text/background pairs asserted by WCAG 2.2 AA tests (REQ-020 / TEST-016).
    public static let requiredContrastPairs: [(name: String, foreground: RGBColor, background: RGBColor, minimum: Double)] = [
        ("textPrimary/bgCanvas", textPrimary, bgCanvas, 4.5),
        ("textPrimary/bgSurface", textPrimary, bgSurface, 4.5),
        ("textPrimary/bgSubtle", textPrimary, bgSubtle, 4.5),
        ("textSecondary/bgCanvas", textSecondary, bgCanvas, 4.5),
        ("textSecondary/bgSurface", textSecondary, bgSurface, 4.5),
        ("textSecondary/bgSubtle", textSecondary, bgSubtle, 4.5),
        ("textMuted/bgCanvas", textMuted, bgCanvas, 4.5),
        ("textMuted/bgSurface", textMuted, bgSurface, 4.5),
        ("textMuted/bgSubtle", textMuted, bgSubtle, 4.5),
        ("borderControl/bgSurface", borderControl, bgSurface, 3.0),
        ("borderControl/bgCanvas", borderControl, bgCanvas, 3.0),
        ("borderControl/bgSubtle", borderControl, bgSubtle, 3.0),
        ("brandTeal/bgCanvas", brandTeal, bgCanvas, 4.5),
        ("brandTeal/bgSurface", brandTeal, bgSurface, 4.5),
        ("brandTeal/brandTealTint", brandTeal, brandTealTint, 4.5),
        ("accentCoral/bgSurface", accentCoral, bgSurface, 4.5),
        ("accentDangerText/accentDangerTint", accentDangerText, accentDangerTint, 4.5),
        ("accentDangerText/bgSubtle", accentDangerText, bgSubtle, 4.5),
        ("accentAmber/accentAmberTint", accentAmber, accentAmberTint, 4.5),
        ("accentAmber/bgCanvas", accentAmber, bgCanvas, 4.5),
        ("namedFg/namedBg", namedFg, namedBg, 4.5),
        ("textSecondary/ground", textSecondary, ground, 4.5),
        ("darkTextSecondary/darkGround", darkTextSecondary, darkGround, 4.5),
        ("brandTeal/ground", brandTeal, ground, 4.5),
        ("darkBrandTeal/darkGround", darkBrandTeal, darkGround, 4.5),
        ("accentAmber/ground", accentAmber, ground, 4.5),
        ("pillText/pillBg", pillText, pillBg, 4.5)
    ]
}

public extension DesignTokens {
    // Dark-appearance counterparts. Verified >= WCAG 2.2 AA against dark materials.
    static let darkBgCanvas = RGBColor(hex: "#1C1C1E")!
    static let darkBgSurface = RGBColor(hex: "#2C2C2E")!
    static let darkBgSubtle = RGBColor(hex: "#242426")!
    static let darkBorderHairline = RGBColor(hex: "#3A3A3C")!
    static let darkBorderControl = RGBColor(hex: "#8E8E93")!
    static let darkTextPrimary = RGBColor(hex: "#F5F5F7")!
    static let darkTextSecondary = RGBColor(hex: "#C7C7CC")!
    static let darkTextMuted = RGBColor(hex: "#B8B8BE")!
    static let darkBrandTeal = RGBColor(hex: "#5FD4C4")!
    static let darkBrandTealHover = RGBColor(hex: "#7BE3D5")!
    static let darkBrandTealTint = RGBColor(hex: "#143C37")!
    static let darkAccentCoral = RGBColor(hex: "#FF8A7A")!
    static let darkAccentDangerText = RGBColor(hex: "#FF8C99")!
    static let darkAccentDangerTint = RGBColor(hex: "#3A2320")!
    static let darkAccentAmber = RGBColor(hex: "#FFB84D")!
    static let darkAccentAmberTint = RGBColor(hex: "#3A2E1A")!
    static let darkNamedBg = RGBColor(hex: "#232A3D")!
    static let darkNamedFg = RGBColor(hex: "#B9C6F2")!
    /// Fill behind white button labels in dark appearance (white on it is >= 4.5:1).
    static let darkBrandFill = RGBColor(hex: "#0B7A6D")!
    /// Foreground ink placed on filled brand/danger controls.
    static let onBrandLight = RGBColor(hex: "#FFFFFF")!
    static let onBrandDark = RGBColor(hex: "#0B1F1C")!
    // Window ground: First Light in light appearance, Night in dark.
    static let ground = RGBColor(hex: "#FBFAFE")!
    static let darkGround = RGBColor(hex: "#071613")!
    /// Selected tab. Teal is for the main action.
    static let selectedSegment = RGBColor(hex: "#FFFFFF")!
    static let darkSelectedSegment = RGBColor(hex: "#4B5C58")!
    // Voices, in `VoiceMap` order: you, then the people who speak most.
    static let voices = ["#08806F", "#8A6FE0", "#3E93B8", "#C76A9C"].map { RGBColor(hex: $0)! }
    static let darkVoices = ["#5FD4C4", "#B39CFC", "#6BBDED", "#F09CC4"].map { RGBColor(hex: $0)! }
    static let white = RGBColor(hex: "#FFFFFF")!
    static let black = RGBColor(hex: "#000000")!
}

/// Builds SwiftUI colors that resolve light/dark values from the current `NSAppearance`.
private enum AdaptiveColor {
    static func hex(light: RGBColor, dark: RGBColor) -> Color {
        resolve(light: light.nsColor, dark: dark.nsColor)
    }

    static func translucent(
        light: RGBColor, lightAlpha: CGFloat,
        dark: RGBColor, darkAlpha: CGFloat
    ) -> Color {
        let lightColor = NSColor(
            srgbRed: CGFloat(light.red),
            green: CGFloat(light.green),
            blue: CGFloat(light.blue),
            alpha: lightAlpha
        )
        let darkColor = NSColor(
            srgbRed: CGFloat(dark.red),
            green: CGFloat(dark.green),
            blue: CGFloat(dark.blue),
            alpha: darkAlpha
        )
        return resolve(light: lightColor, dark: darkColor)
    }

    private static func resolve(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? dark : light
        })
    }
}

/// SwiftUI facade over the Editorial Paper tokens. Colors adapt to light/dark system appearance.
public enum EditorialPaper {
    // Colors
    public static let bgCanvas = AdaptiveColor.hex(light: DesignTokens.bgCanvas, dark: DesignTokens.darkBgCanvas)
    public static let bgSurface = AdaptiveColor.hex(light: DesignTokens.bgSurface, dark: DesignTokens.darkBgSurface)
    public static let bgSubtle = AdaptiveColor.hex(light: DesignTokens.bgSubtle, dark: DesignTokens.darkBgSubtle)
    public static let borderHairline = AdaptiveColor.hex(light: DesignTokens.borderHairline, dark: DesignTokens.darkBorderHairline)
    public static let borderControl = AdaptiveColor.hex(light: DesignTokens.borderControl, dark: DesignTokens.darkBorderControl)
    public static let textPrimary = AdaptiveColor.hex(light: DesignTokens.textPrimary, dark: DesignTokens.darkTextPrimary)
    public static let textSecondary = AdaptiveColor.hex(light: DesignTokens.textSecondary, dark: DesignTokens.darkTextSecondary)
    public static let textMuted = AdaptiveColor.hex(light: DesignTokens.textMuted, dark: DesignTokens.darkTextMuted)
    public static let brandTeal = AdaptiveColor.hex(light: DesignTokens.brandTeal, dark: DesignTokens.darkBrandTeal)
    public static let brandTealHover = AdaptiveColor.hex(light: DesignTokens.brandTealHover, dark: DesignTokens.darkBrandTealHover)
    public static let brandTealTint = AdaptiveColor.hex(light: DesignTokens.brandTealTint, dark: DesignTokens.darkBrandTealTint)
    public static let accentCoral = AdaptiveColor.hex(light: DesignTokens.accentCoral, dark: DesignTokens.darkAccentCoral)
    public static let accentDangerText = AdaptiveColor.hex(light: DesignTokens.accentDangerText, dark: DesignTokens.darkAccentDangerText)
    public static let accentDangerTint = AdaptiveColor.hex(light: DesignTokens.accentDangerTint, dark: DesignTokens.darkAccentDangerTint)
    public static let accentAmber = AdaptiveColor.hex(light: DesignTokens.accentAmber, dark: DesignTokens.darkAccentAmber)
    public static let accentAmberTint = AdaptiveColor.hex(light: DesignTokens.accentAmberTint, dark: DesignTokens.darkAccentAmberTint)
    public static let namedBg = AdaptiveColor.hex(light: DesignTokens.namedBg, dark: DesignTokens.darkNamedBg)
    public static let namedFg = AdaptiveColor.hex(light: DesignTokens.namedFg, dark: DesignTokens.darkNamedFg)
    public static let ground = AdaptiveColor.hex(light: DesignTokens.ground, dark: DesignTokens.darkGround)
    static let selectedSegment = AdaptiveColor.hex(light: DesignTokens.selectedSegment, dark: DesignTokens.darkSelectedSegment)
    /// Fill of the floating sidebar. The landscape blurs itself behind it.
    static let panelFill = LinearGradient(colors: [
        AdaptiveColor.translucent(light: DesignTokens.white, lightAlpha: 0.55, dark: DesignTokens.white, darkAlpha: 0.11),
        AdaptiveColor.translucent(light: DesignTokens.white, lightAlpha: 0.44, dark: DesignTokens.darkVoices[0], darkAlpha: 0.11),
        AdaptiveColor.translucent(light: DesignTokens.white, lightAlpha: 0.32, dark: DesignTokens.darkVoices[0], darkAlpha: 0.085),
    ], startPoint: .top, endPoint: .bottom)
    /// Over the landscape, behind the meeting list.
    static let frost = AdaptiveColor.translucent(light: DesignTokens.ground, lightAlpha: 0.82, dark: RGBColor(hex: "#0A1F1B")!, darkAlpha: 0.72)
    static let glassRim = LinearGradient(stops: [
        .init(color: .white.opacity(0.6), location: 0), .init(color: .white.opacity(0.1), location: 0.32),
        .init(color: .white.opacity(0.1), location: 0.66), .init(color: .white.opacity(0.5), location: 1),
    ], startPoint: .topLeading, endPoint: .bottomTrailing)
    /// Behind the selected row in the sidebar and the meeting list.
    static let selection = AdaptiveColor.translucent(light: RGBColor(hex: "#06231F")!, lightAlpha: 0.08, dark: DesignTokens.white, darkAlpha: 0.13)
    /// One colour per person, in `VoiceMap` order.
    static let voices = zip(DesignTokens.voices, DesignTokens.darkVoices).map { AdaptiveColor.hex(light: $0, dark: $1) }
    /// Fills for prominent buttons; the system draws a white label on them.
    public static let brandFill = AdaptiveColor.hex(light: DesignTokens.brandTeal, dark: DesignTokens.darkBrandFill)
    public static let dangerFill = AdaptiveColor.hex(light: DesignTokens.accentDangerText, dark: DesignTokens.accentDangerText)
    public static let recordingFill = AdaptiveColor.hex(light: DesignTokens.accentCoral, dark: DesignTokens.accentCoral)
    public static let focusRing = AdaptiveColor.hex(light: DesignTokens.brandTeal, dark: DesignTokens.darkBrandTeal)

    // Liquid Glass surface tokens (functional chrome + content materials)
    public static let glassHighlight = AdaptiveColor.translucent(
        light: DesignTokens.white, lightAlpha: 0.85,
        dark: DesignTokens.white, darkAlpha: 0.32
    )
    public static let glassStroke = AdaptiveColor.translucent(
        light: DesignTokens.textPrimary, lightAlpha: 0.12,
        dark: DesignTokens.white, darkAlpha: 0.18
    )
    public static let glassShadow = AdaptiveColor.translucent(
        light: DesignTokens.pillBg, lightAlpha: 0.14,
        dark: DesignTokens.black, darkAlpha: 0.50
    )
    /// Tint for glass floating over arbitrary desktop content: just enough to keep
    /// label contrast >= 4.5:1 on a pure white or pure black backdrop.
    public static let overlayTint = AdaptiveColor.translucent(
        light: DesignTokens.white, lightAlpha: 0.30,
        dark: DesignTokens.black, darkAlpha: 0.48
    )
    public static let contentSurfaceTint = AdaptiveColor.translucent(
        light: DesignTokens.bgSurface, lightAlpha: 0.50,
        dark: DesignTokens.white, darkAlpha: 0.07
    )
    public static let controlSurfaceTint = AdaptiveColor.translucent(
        light: DesignTokens.bgSurface, lightAlpha: 0.36,
        dark: DesignTokens.white, darkAlpha: 0.07
    )
    // Typography (native SF only: bold system display, SF body, monospacedDigit timestamps)
    public static func displayTitle(_ size: CGFloat = 26) -> Font {
        .system(size: size, weight: .semibold, design: .default)
    }

    public static let sectionHeading = Font.system(size: 15, weight: .semibold)
    public static let body = Font.system(size: 14, weight: .regular)
    public static let bodyEmphasis = Font.system(size: 14, weight: .medium)
    public static let label = Font.system(size: 13, weight: .medium)
    public static let caption = Font.system(size: 12, weight: .medium)
    public static let timestamp = Font.system(size: 11.5, weight: .medium).monospacedDigit()

    // Metrics
    public static let radiusCard = DesignTokens.radiusCard
    public static let radiusControl = DesignTokens.radiusControl
    public static let space4 = DesignTokens.space4
    public static let space8 = DesignTokens.space8
    public static let space12 = DesignTokens.space12
    public static let space16 = DesignTokens.space16
    public static let space20 = DesignTokens.space20
    public static let space24 = DesignTokens.space24
    public static let space32 = DesignTokens.space32
}
