import AppKit

/// Borderless, non-activating floating panel for the Flow Bar (`VIEW-02`, REQ-020).
///
/// Critical behaviors: `.nonactivatingPanel`, `.canJoinAllSpaces`,
/// `.fullScreenAuxiliary`, and `hidesOnDeactivate = false` so the Flow Bar stays
/// visible over full-screen Spaces without stealing keyboard focus.
public final class FlowBarPanel: NSPanel {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    public init(size: CGSize = CGSize(width: 56, height: 8)) {
        super.init(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        // The window server draws the shadow outside the panel; a SwiftUI shadow
        // would be clipped to the panel's bounds.
        hasShadow = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        animationBehavior = .none
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isRestorable = false
    }
}
