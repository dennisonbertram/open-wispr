import AppKit
import SwiftUI

/// Owns the Flow Bar `NSPanel` and animates it between `FlowBarState` values.
@MainActor
public final class FlowBarController {
    public let panel: FlowBarPanel
    public private(set) var currentState: FlowBarState
    /// Called after an auto-dismissing toast/error returns to idle.
    public var onAutoDismiss: (() -> Void)?
    /// Live microphone levels for the waveform: takes the number of bars.
    public var levels: (Int) -> [CGFloat] = { _ in [] }

    private var dismissTask: Task<Void, Never>?

    public init(initialState: FlowBarState = .idle) {
        self.currentState = initialState
        self.panel = FlowBarPanel(size: FlowBarMetrics.size(for: initialState))
        let hosting = NSHostingView(rootView: FlowBarView(state: initialState, openHistory: { [weak panel] in panel?.onClick?() }))
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        panel.setFrame(frame(for: initialState), display: false)
    }

    /// Renders a new state, resizing and repositioning the panel on the focused display.
    public func render(_ state: FlowBarState) {
        dismissTask?.cancel()
        dismissTask = nil
        currentState = state
        panel.ignoresMouseEvents = !state.opensHistory

        guard state.isVisible else {
            panel.orderOut(nil)
            return
        }

        let targetFrame = frame(for: state)
        if let hosting = panel.contentView as? NSHostingView<FlowBarView> {
            hosting.rootView = FlowBarView(state: state, levels: levels, openHistory: { [weak panel] in panel?.onClick?() })
        }

        if panel.isVisible {
            NSAnimationContext.runAnimationGroup { context in
                // Swells a little past its size when it starts listening.
                context.duration = state == .listening ? 0.32 : 0.16
                context.timingFunction = state == .listening
                    ? CAMediaTimingFunction(controlPoints: 0.2, 1.4, 0.4, 1)
                    : CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(targetFrame, display: true)
            }
        } else {
            panel.setFrame(targetFrame, display: true)
            panel.orderFrontRegardless()
        }

        switch state {
        case .toast, .error:
            dismissTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.currentState == state else { return }
                    self.render(.idle)
                    self.onAutoDismiss?()
                }
            }
        default:
            break
        }
    }

    public func hide() {
        render(.hidden)
    }

    private func frame(for state: FlowBarState) -> CGRect {
        let size = FlowBarMetrics.size(for: state)
        let screen = screenForFocus() ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = FlowBarMetrics.origin(for: size, in: visibleFrame)
        let frame = CGRect(origin: origin, size: size)
        // The idle pill is 8 pt tall; a larger invisible margin makes it easy to click.
        return state == .idle ? frame.insetBy(dx: -8, dy: -8) : frame
    }

    private func screenForFocus() -> NSScreen? {
        // Prefer the screen containing the mouse pointer (closest approximation of the
        // active focus display without requiring Accessibility APIs).
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }
}
