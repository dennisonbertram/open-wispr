import AppKit
import OpenWisprCore

@main
enum OpenWisprAppMain {
    @MainActor
    static func main() {
        if MeetBridge.runIfStartedByChrome() { return }
        if MCPServer.runIfRequested() { return }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
