import AppKit
import SwiftUI

/// Liquid Glass design constants for the functional chrome layer.
///
/// The window itself is one behind-window material. Content-layer cards are
/// quiet translucent fills on it (`.glassContentSurface(cornerRadius:)`), while
/// the sidebar, floating overlays and controls use the native Liquid Glass APIs
/// on macOS 26+ (`glassEffect`, `GlassEffectContainer`, `.buttonStyle(.glass)`),
/// with material-based fallbacks on macOS 14–15.
public enum GlassDesign {
    // Radii
    public static let cardRadius: CGFloat = 16
    public static let controlRadius: CGFloat = 10
    public static let modalRadius: CGFloat = 26
    public static let calloutRadius: CGFloat = 12
    /// Floating sidebar panel: concentric with the unified-toolbar window corner.
    public static let sidebarRadius: CGFloat = 18
    public static let sidebarInset: CGFloat = 8
    /// Height of the unified titlebar band the traffic lights sit in.
    public static let titlebarHeight: CGFloat = 52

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
    public static let chromeShadowRadius: CGFloat = 12
    public static let chromeShadowY: CGFloat = 5
    public static let hoverScale: CGFloat = 1.015
    public static let pressScale: CGFloat = 0.97
    public static let animationDuration: Double = 0.14

    /// Rim for the macOS 14–15 material fallback (native glass draws its own).
    static func specularBorder(increaseContrast: Bool = false) -> LinearGradient {
        let colors = increaseContrast
            ? [EditorialPaper.borderControl, EditorialPaper.borderControl]
            : [EditorialPaper.glassHighlight, EditorialPaper.glassStroke, EditorialPaper.glassHighlight.opacity(0.25)]
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// MARK: - Window chrome

/// Unified translucent titlebar shared by the main and setup windows: content
/// (and its behind-window material) runs edge to edge under the traffic lights.
@MainActor
public enum GlassWindowChrome {
    public static func apply(to window: NSWindow) {
        window.styleMask.insert(.fullSizeContentView)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        // An empty unified toolbar gives macOS 26 its larger window corner radius
        // and insets the traffic lights to match the floating glass sidebar.
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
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

// MARK: - Window background

/// Full-window behind-window material, so the desktop shows through the window
/// (and refracts again in the glass above it). The light tint only steadies text
/// contrast. Falls back to a solid canvas with Reduce Transparency.
public struct AppWindowGlassBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init() {}

    public var body: some View {
        ZStack {
            if reduceTransparency {
                EditorialPaper.bgCanvas
            } else {
                VisualEffectView(material: .underWindowBackground, state: .active)
                EditorialPaper.windowTint
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Content-layer surfaces

/// Content-layer surface: a quiet translucent fill on the window material.
/// Deliberately not `glassEffect`, and no fake rim or shadow — Liquid Glass is
/// reserved for the functional layer. Increase Contrast adds a real outline.
private struct ContentSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(reduceTransparency ? EditorialPaper.bgSurface : EditorialPaper.contentSurfaceTint)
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

// MARK: - Focus helper

public extension View {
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

}
