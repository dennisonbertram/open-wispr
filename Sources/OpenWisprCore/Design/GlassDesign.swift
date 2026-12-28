import AppKit
import SwiftUI

/// Constants for the few surfaces the app draws itself: the Flow Bar, the meeting
/// banner and tinted callouts. Everything else (sidebar, toolbar, search, lists,
/// forms, sheets, buttons) is a system component, which brings Liquid Glass on
/// macOS 26+ and the matching standard look on macOS 14–15.
public enum GlassDesign {
    // Radii
    public static let cardRadius: CGFloat = 16
    public static let controlRadius: CGFloat = 10
    /// Highlighted rows. Matches the selection that macOS draws in the sidebar and lists.
    public static let rowRadius: CGFloat = 8
    public static let modalRadius: CGFloat = 26
    public static let calloutRadius: CGFloat = 12

    // Spacing & metrics
    public static let calloutPadding: CGFloat = 12
    public static let borderWidth: CGFloat = 1
    public static let highContrastBorderWidth: CGFloat = 1.5
    public static let focusRingWidth: CGFloat = 2
    public static let chromeShadowRadius: CGFloat = 12
    public static let chromeShadowY: CGFloat = 5

    /// Rim for the macOS 14–15 material fallback (native glass draws its own).
    static func specularBorder(increaseContrast: Bool = false) -> LinearGradient {
        let colors = increaseContrast
            ? [EditorialPaper.borderControl, EditorialPaper.borderControl]
            : [EditorialPaper.glassHighlight, EditorialPaper.glassStroke, EditorialPaper.glassHighlight.opacity(0.25)]
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// MARK: - Content-layer surfaces

/// Content-layer surface: the system fill that grouped forms use.
/// Deliberately not `glassEffect`, and no fake rim or shadow — Liquid Glass is
/// reserved for the functional layer. Increase Contrast adds a real outline.
private struct ContentSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color?
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(Color(nsColor: .quaternarySystemFill))
                    if let tint { shape.fill(tint.opacity(0.14)) }
                }
            }
            .overlay {
                if colorSchemeContrast == .increased {
                    shape.strokeBorder(EditorialPaper.borderControl, lineWidth: GlassDesign.borderWidth)
                }
            }
    }
}

/// Small status/metadata capsule. Content layer: tinted fill, never glass.
private struct StatusCapsuleModifier: ViewModifier {
    let color: Color
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    func body(content: Content) -> some View {
        content
            .font(EditorialPaper.caption)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.14)))
            .overlay {
                if colorSchemeContrast == .increased {
                    Capsule().strokeBorder(color, lineWidth: GlassDesign.borderWidth)
                }
            }
    }
}

public extension View {
    /// Content-layer surface (cards, panels, callouts).
    func glassContentSurface(cornerRadius: CGFloat = GlassDesign.cardRadius, tint: Color? = nil) -> some View {
        modifier(ContentSurfaceModifier(cornerRadius: cornerRadius, tint: tint))
    }

    /// Inline status/metadata capsule in `color`.
    func statusCapsule(_ color: Color) -> some View {
        modifier(StatusCapsuleModifier(color: color))
    }
}

// MARK: - Functional-layer Liquid Glass chrome

/// Applies functional-layer Liquid Glass to the view itself (`glassEffect` on
/// macOS 26+, translucent material fallback on macOS 14–15).
public struct GlassChromeModifier: ViewModifier {
    private let shape: AnyShape
    private let tint: Color?
    private let interactive: Bool

    public init(cornerRadius: CGFloat = GlassDesign.controlRadius, tint: Color? = nil, interactive: Bool = false) {
        self.shape = AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        self.tint = tint
        self.interactive = interactive
    }

    public init(capsule tint: Color? = nil, interactive: Bool = false) {
        self.shape = AnyShape(Capsule())
        self.tint = tint
        self.interactive = interactive
    }

    public func body(content: Content) -> some View {
        content.modifier(
            GlassChromeEffectModifier(
                shape: shape,
                tint: tint,
                interactive: interactive
            )
        )
    }
}

private struct GlassChromeEffectModifier: ViewModifier {
    let shape: AnyShape
    let tint: Color?
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var increaseContrast: Bool { colorSchemeContrast == .increased }

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(shape.fill(EditorialPaper.bgSurface))
                .overlay(
                    shape.stroke(
                        EditorialPaper.borderControl.opacity(increaseContrast ? 1 : 0.7),
                        lineWidth: increaseContrast ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth
                    )
                )
        } else if #available(macOS 26.0, *) {
            content
                .glassEffect(Self.glass(tint: tint, interactive: interactive), in: shape)
        } else {
            content
                .background {
                    ZStack {
                        shape.fill(.regularMaterial)
                        if let tint {
                            shape.fill(tint.opacity(0.16))
                        }
                        shape.fill(EditorialPaper.contentSurfaceTint.opacity(0.6))
                    }
                }
                .overlay(
                    shape.stroke(
                        GlassDesign.specularBorder(increaseContrast: increaseContrast),
                        lineWidth: increaseContrast ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth
                    )
                )
                .compositingGroup()
                .shadow(
                    color: EditorialPaper.glassShadow,
                    radius: GlassDesign.chromeShadowRadius,
                    x: 0,
                    y: GlassDesign.chromeShadowY
                )
        }
    }

    @available(macOS 26.0, *)
    private static func glass(tint: Color?, interactive: Bool) -> Glass {
        var glass: Glass = .regular
        if let tint {
            glass = glass.tint(tint)
        }
        if interactive {
            glass = glass.interactive()
        }
        return glass
    }
}

public extension View {
    /// Functional-layer glass surface (toolbars, banners, floating overlays).
    func glassChromeSurface(
        cornerRadius: CGFloat = GlassDesign.controlRadius,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(GlassChromeModifier(cornerRadius: cornerRadius, tint: tint, interactive: interactive))
    }

    /// Capsule-shaped functional-layer glass surface (pills, compact controls).
    func glassCapsuleChrome(tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(GlassChromeModifier(capsule: tint, interactive: interactive))
    }
}
