import AppKit
import SwiftUI

/// Hosts the main window and toggles the Dock policy:
/// `.accessory` while closed, `.regular` while the window is open.
@MainActor
public final class MainWindowController: NSObject, NSWindowDelegate {
    public let window: NSWindow
    private let model: AppModel
    private let actions: AppActions

    public init(model: AppModel, actions: AppActions) {
        self.model = model
        self.actions = actions
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "OpenWispr"
        window.minSize = NSSize(width: 900, height: 640)
        window.contentMinSize = NSSize(width: 900, height: 640)
        window.toolbarStyle = .unified
        // Each screen shows its own title, beside the floating sidebar.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.center()
        window.setFrameAutosaveName("OpenWisprMainWindow")
        // A saved frame can come back mostly off-screen after a display change or
        // an automation move; bring the window back to a usable position.
        if !Self.isUsablyOnScreen(window.frame) {
            window.center()
        }
        let hostingView = NSHostingView(rootView: MainWindowView(model: model, actions: actions))
        // Lets SwiftUI's `.toolbar` and `.navigationTitle` drive this window.
        hostingView.sceneBridgingOptions = .all
        window.contentView = hostingView
        self.window = window
        super.init()
        window.delegate = self
    }

    public func show(activate: Bool = true) {
        NSApp.setActivationPolicy(.regular)
        let isOpening = !window.isVisible
        window.makeKeyAndOrderFront(nil)
        // AppKit would otherwise focus the search field every time the window opens.
        if isOpening { window.makeFirstResponder(nil) }
        if activate {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    public func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    private static func isUsablyOnScreen(_ frame: NSRect) -> Bool {
        NSScreen.screens.contains { screen in
            let intersection = screen.visibleFrame.intersection(frame)
            guard !intersection.isNull else { return false }
            return intersection.width >= min(frame.width * 0.75, 600)
                && intersection.height >= min(frame.height * 0.75, 500)
        }
    }
}
