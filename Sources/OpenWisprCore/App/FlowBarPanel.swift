import AppKit

/// Borderless, non-activating floating panel for the Flow Bar (`VIEW-02`, REQ-020).
///
/// Critical behaviors: `.nonactivatingPanel`, `.canJoinAllSpaces`,
/// `.fullScreenAuxiliary`, and `hidesOnDeactivate = false` so the Flow Bar stays
/// visible over full-screen Spaces without stealing keyboard focus.
public final class FlowBarPanel: NSPanel {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    /// Runs on a click. Only reached while `ignoresMouseEvents` is false.
    var onClick: (() -> Void)?

    // Handled here, not in SwiftUI, so the first click works while another app is active.
    public override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseUp {
            // Releasing outside the pill cancels the click, like any button.
            if CGRect(origin: .zero, size: frame.size).contains(event.locationInWindow) { onClick?() }
        } else {
            super.sendEvent(event)
        }
    }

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
        allowsToolTipsWhenApplicationIsInactive = true
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isRestorable = false
    }
}
