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
    public static let accentCoral = RGBColor(hex: "#C84B28")!
    public static let accentDangerText = RGBColor(hex: "#A63418")!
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
        ("pillText/pillBg", pillText, pillBg, 4.5)
    ]
}

/// SwiftUI facade over the Editorial Paper tokens.
public enum EditorialPaper {
    // Colors
    public static let bgCanvas = DesignTokens.bgCanvas.color
    public static let bgSurface = DesignTokens.bgSurface.color
    public static let bgSubtle = DesignTokens.bgSubtle.color
    public static let borderHairline = DesignTokens.borderHairline.color
    public static let borderControl = DesignTokens.borderControl.color
    public static let textPrimary = DesignTokens.textPrimary.color
    public static let textSecondary = DesignTokens.textSecondary.color
    public static let textMuted = DesignTokens.textMuted.color
    public static let brandTeal = DesignTokens.brandTeal.color
    public static let brandTealHover = DesignTokens.brandTealHover.color
    public static let brandTealTint = DesignTokens.brandTealTint.color
    public static let accentCoral = DesignTokens.accentCoral.color
    public static let accentDangerText = DesignTokens.accentDangerText.color
    public static let accentDangerTint = DesignTokens.accentDangerTint.color
    public static let accentAmber = DesignTokens.accentAmber.color
    public static let accentAmberTint = DesignTokens.accentAmberTint.color
    public static let namedBg = DesignTokens.namedBg.color
    public static let namedFg = DesignTokens.namedFg.color
    public static let pillBg = DesignTokens.pillBg.color
    public static let pillText = DesignTokens.pillText.color
    public static let focusRing = DesignTokens.brandTeal.color

    // Typography (zero webfonts: system serif / sans / monospace)
    public static func displayTitle(_ size: CGFloat = 26) -> Font {
        .system(size: size, weight: .semibold, design: .serif)
    }

    public static let sectionHeading = Font.system(size: 15, weight: .semibold)
    public static let body = Font.system(size: 14, weight: .regular)
    public static let bodyEmphasis = Font.system(size: 14, weight: .medium)
    public static let label = Font.system(size: 13, weight: .medium)
    public static let caption = Font.system(size: 12, weight: .medium)
    public static let timestamp = Font.system(size: 11.5, weight: .medium, design: .monospaced)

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

    public static let floatingShadow = Color.black.opacity(0.22)
}
