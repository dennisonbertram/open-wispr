import AppKit
import SwiftUI

/// Liquid Glass design constants for the functional chrome layer.
///
/// Content-layer cards/badges use standard translucent materials
/// (`GlassContentBackground` / `.glassContentSurface(cornerRadius:)`), while
/// navigation, toolbars, floating overlays and controls use the native
/// Liquid Glass APIs on macOS 26+ (`glassEffect`, `GlassEffectContainer`,
/// `.buttonStyle(.glass)`), with material-based fallbacks on macOS 14–15.
public enum GlassDesign {
    // Radii
    public static let cardRadius: CGFloat = 20
    public static let controlRadius: CGFloat = 14
    public static let calloutRadius: CGFloat = 16
    public static let capsuleRadius: CGFloat = 999

    // Spacing & metrics
    public static let clusterSpacing: CGFloat = 12
    public static let cardPadding: CGFloat = 16
    public static let calloutPadding: CGFloat = 12
    public static let pillHorizontalPadding: CGFloat = 10
    public static let pillVerticalPadding: CGFloat = 5
    public static let borderWidth: CGFloat = 1
    public static let highContrastBorderWidth: CGFloat = 1.5
    public static let focusRingWidth: CGFloat = 2
    public static let focusRingOffset: CGFloat = 3
    public static let shadowRadius: CGFloat = 14
    public static let shadowY: CGFloat = 6
    public static let chromeShadowRadius: CGFloat = 12
    public static let chromeShadowY: CGFloat = 5
    public static let hoverScale: CGFloat = 1.015
    public static let pressScale: CGFloat = 0.97
    public static let animationDuration: Double = 0.14

    /// Specular rim used on content materials and glass fallbacks.
    public static func specularBorder(increaseContrast: Bool = false) -> LinearGradient {
        let colors: [Color]
        if increaseContrast {
            colors = [EditorialPaper.glassHighlight, EditorialPaper.borderControl, EditorialPaper.borderControl]
        } else {
            colors = [EditorialPaper.glassHighlight, EditorialPaper.glassStroke, EditorialPaper.glassHighlight.opacity(0.25)]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// MARK: - NSVisualEffectView bridge

/// Thin `NSViewRepresentable` wrapper around `NSVisualEffectView`.
public struct VisualEffectView: NSViewRepresentable {
    public var material: NSVisualEffectView.Material
    public var blendingMode: NSVisualEffectView.BlendingMode
    public var state: NSVisualEffectView.State
    public var isEmphasized: Bool

    public init(
        material: NSVisualEffectView.Material = .underWindowBackground,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow,
        state: NSVisualEffectView.State = .followsWindowActiveState,
        isEmphasized: Bool = false
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.state = state
        self.isEmphasized = isEmphasized
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        view.isEmphasized = isEmphasized
        view.wantsLayer = true
        view.autoresizingMask = [.width, .height]
        return view
    }

    public func updateNSView(_ view: NSVisualEffectView, context: Context) {
        if view.material != material { view.material = material }
        if view.blendingMode != blendingMode { view.blendingMode = blendingMode }
        if view.state != state { view.state = state }
        if view.isEmphasized != isEmphasized { view.isEmphasized = isEmphasized }
    }
}

// MARK: - Window & sidebar backgrounds (functional vault layer)

/// Full-window `NSVisualEffectView` `.underWindowBackground` paired with a
/// subtle adaptive warm tint. Falls back to a solid canvas with Reduce Transparency.
public struct AppWindowGlassBackground: View {
    private let tint: Color
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(tint: Color = EditorialPaper.windowTint) {
        self.tint = tint
    }

    public var body: some View {
        ZStack {
            if reduceTransparency {
                EditorialPaper.bgCanvas
            } else {
                VisualEffectView(
                    material: .underWindowBackground,
                    blendingMode: .behindWindow,
                    state: .followsWindowActiveState
                )
                tint
                LinearGradient(
                    colors: [
                        EditorialPaper.glassHighlight.opacity(0.06),
                        Color.clear,
                        EditorialPaper.glassShadow.opacity(0.18)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Sidebar chrome background using the native `.sidebar` vibrancy material.
public struct SidebarGlassBackground: View {
    private let tint: Color
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(tint: Color = EditorialPaper.sidebarTint) {
        self.tint = tint
    }

    public var body: some View {
        ZStack {
            if reduceTransparency {
                EditorialPaper.bgSubtle
            } else {
                VisualEffectView(
                    material: .sidebar,
                    blendingMode: .behindWindow,
                    state: .followsWindowActiveState
                )
                tint
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Content-layer material surface

/// Content-layer surface: standard `.regularMaterial` with an adaptive tint,
/// specular border gradient and soft shadow. Deliberately does NOT use
/// `glassEffect` — Liquid Glass is reserved for the functional layer.
public struct GlassContentBackground: View {
    private let cornerRadius: CGFloat
    private let tint: Color?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    public init(cornerRadius: CGFloat = GlassDesign.cardRadius, tint: Color? = nil) {
        self.cornerRadius = cornerRadius
        self.tint = tint
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    private var increaseContrast: Bool { colorSchemeContrast == .increased }

    public var body: some View {
        ZStack {
            if reduceTransparency {
                shape.fill(EditorialPaper.bgSurface)
            } else {
                shape.fill(.regularMaterial)
                shape.fill(EditorialPaper.contentSurfaceTint)
                if let tint {
                    shape.fill(tint.opacity(0.10))
                }
            }
            shape.strokeBorder(
                GlassDesign.specularBorder(increaseContrast: increaseContrast),
                lineWidth: increaseContrast ? GlassDesign.highContrastBorderWidth : GlassDesign.borderWidth
            )
        }
        .compositingGroup()
        .shadow(color: EditorialPaper.glassShadow, radius: GlassDesign.shadowRadius, x: 0, y: GlassDesign.shadowY)
        .accessibilityHidden(true)
    }
}

public extension View {
    /// Applies the content-layer material surface (cards, panels, list rows).
    func glassContentSurface(cornerRadius: CGFloat = GlassDesign.cardRadius, tint: Color? = nil) -> some View {
        background(GlassContentBackground(cornerRadius: cornerRadius, tint: tint))
    }
}

// MARK: - Functional-layer Liquid Glass chrome

/// Functional-layer Liquid Glass background for toolbars, floating overlays,
/// popovers and banners.
///
/// On macOS 26+ this applies native `glassEffect(_:in:)` (`.regular`, optional
/// `.tint`, optional `.interactive()`), or a solid material fallback when
/// Reduce Transparency is on. On macOS 14–15 it renders a translucent material
/// with tint, specular highlight border and shadow.
public struct GlassChromeBackground: View {
    private let shape: AnyShape
    private let tint: Color?
    private let interactive: Bool

    public init(cornerRadius: CGFloat = GlassDesign.controlRadius, tint: Color? = nil, interactive: Bool = false) {
        self.shape = AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        self.tint = tint
        self.interactive = interactive
    }

    public init(capsuleTint tint: Color? = nil, interactive: Bool = false) {
        self.shape = AnyShape(Capsule())
        self.tint = tint
        self.interactive = interactive
    }

    public var body: some View {
        Color.clear
            .modifier(
                GlassChromeEffectModifier(
                    shape: shape,
                    tint: tint,
                    interactive: interactive
                )
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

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

// MARK: - Glass cluster

/// Groups adjacent Liquid Glass controls so they blend and morph together via
/// `GlassEffectContainer` on macOS 26+. Plain content on macOS 14–15.
public struct GlassCluster<Content: View>: View {
    private let spacing: CGFloat?
    private let content: Content

    public init(spacing: CGFloat? = GlassDesign.clusterSpacing, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    @ViewBuilder
    public var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

// MARK: - Focus & hover helpers

public extension View {
    /// Visible `2px` brand teal keyboard focus ring for rounded controls.
    func glassFocusRing(
        _ isFocused: Bool,
        cornerRadius: CGFloat = GlassDesign.controlRadius
    ) -> some View {
        overlay(
            RoundedRectangle(cornerRadius: cornerRadius + 2, style: .continuous)
                .stroke(
                    EditorialPaper.focusRing,
                    lineWidth: isFocused ? GlassDesign.focusRingWidth : 0
                )
                .padding(-GlassDesign.focusRingOffset)
                .allowsHitTesting(false)
        )
    }

    /// Visible `2px` brand teal keyboard focus ring for capsule controls.
    func glassCapsuleFocusRing(_ isFocused: Bool) -> some View {
        overlay(
            Capsule()
                .stroke(
                    EditorialPaper.focusRing,
                    lineWidth: isFocused ? GlassDesign.focusRingWidth : 0
                )
                .padding(-GlassDesign.focusRingOffset)
                .allowsHitTesting(false)
        )
    }

    /// Subtle hover scale for functional-layer controls.
    func glassHoverScale(_ scale: CGFloat = GlassDesign.hoverScale) -> some View {
        modifier(GlassHoverModifier(scale: scale))
    }
}

public struct GlassHoverModifier: ViewModifier {
    private let scale: CGFloat
    @State private var isHovering = false

    public init(scale: CGFloat = GlassDesign.hoverScale) {
        self.scale = scale
    }

    public func body(content: Content) -> some View {
        content
            .scaleEffect(isHovering ? scale : 1)
            .animation(.easeOut(duration: GlassDesign.animationDuration), value: isHovering)
            .onHover { hovering in
                isHovering = hovering
            }
    }
}
