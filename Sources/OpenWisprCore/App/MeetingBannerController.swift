import AppKit
import SwiftUI

/// Non-activating floating panel anchored top-right for the `VIEW-02` meeting
/// detection banner (overlays full-screen Spaces without stealing focus).
public final class MeetingBannerPanel: NSPanel {
    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 186),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false // The glass draws its own, inside `shadowMargin`.
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        isRestorable = false
    }

    /// `card` is the visible part. The panel also has room for its shadow.
    func placeTopRight(card: CGSize) {
        let margin = MeetingDetectionBannerView.shadowMargin
        let size = NSSize(width: card.width + 2 * margin, height: card.height + 2 * margin)
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(x: visible.maxX - size.width - 16 + margin, y: visible.maxY - size.height - 12 + margin)
        setFrame(NSRect(origin: origin, size: size), display: true)
    }
}

/// Renders and positions the meeting detection countdown banner.
@MainActor
public final class MeetingBannerController {
    public let panel: MeetingBannerPanel
    private var hosting: NSHostingView<MeetingDetectionBannerView>?
    private var currentCandidate: MeetingCandidate?
    private let onStartHandler: () -> Void
    private let onCopyHandler: () -> Void
    private let onIgnoreHandler: () -> Void
    private let onDismissHandler: () -> Void

    public init(
        onStart: @escaping () -> Void,
        onCopyNotice: @escaping () -> Void,
        onIgnoreApp: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.panel = MeetingBannerPanel()
        self.onStartHandler = onStart
        self.onCopyHandler = onCopyNotice
        self.onIgnoreHandler = onIgnoreApp
        self.onDismissHandler = onDismiss
    }

    /// Shows/updates the banner for `candidate`, or hides it when `nil`.
    public func update(candidate: MeetingCandidate?, countdownRemainingMs: Int64) {
        guard let candidate else {
            if currentCandidate != nil {
                currentCandidate = nil
                panel.orderOut(nil)
            }
            return
        }
        let wasHidden = currentCandidate == nil || !panel.isVisible
        currentCandidate = candidate

        let view = MeetingDetectionBannerView(
            candidate: candidate,
            countdownRemainingMs: countdownRemainingMs,
            countdownDurationMs: MeetingDetector.countdownDurationMs,
            onStart: { [weak self] in self?.onStartHandler() },
            onCopyNotice: { [weak self] in self?.onCopyHandler() },
            onIgnoreApp: { [weak self] in self?.onIgnoreHandler() },
            onDismiss: { [weak self] in self?.onDismissHandler() }
        )
        if let hosting {
            hosting.rootView = view
        } else {
            let created = NSHostingView(rootView: view)
            created.autoresizingMask = [.width, .height]
            panel.contentView = created
            hosting = created
        }

        panel.placeTopRight(card: CGSize(width: 340, height: 186))
        if wasHidden {
            panel.orderFrontRegardless()
        }
    }
}
