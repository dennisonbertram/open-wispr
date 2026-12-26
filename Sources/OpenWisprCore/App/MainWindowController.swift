import AppKit
import SwiftUI

/// Hosts the Liquid Glass main window and toggles the Dock policy:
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
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Open Wispr"
        window.minSize = NSSize(width: 900, height: 640)
        window.contentMinSize = NSSize(width: 900, height: 640)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.center()
        window.setFrameAutosaveName("OpenWisprMainWindow")
        window.contentView = NSHostingView(rootView: MainWindowView(model: model, actions: actions))
        self.window = window
        super.init()
        window.delegate = self
    }

    public func show(activate: Bool = true) {
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        if activate {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    public func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}
