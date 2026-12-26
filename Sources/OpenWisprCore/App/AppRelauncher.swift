import AppKit

/// Relaunches the packaged `.app` so macOS re-reads permission grants (Input
/// Monitoring / Accessibility grants only take effect for a newly launched process).
@MainActor
public enum AppRelauncher {
    /// Opens Finder with the running `.app` selected so it can be added with the
    /// “+” button in System Settings → Input Monitoring / Accessibility.
    public static func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    public static func restartIfAppBundle() {
        let appURL = Bundle.main.bundleURL
        guard appURL.pathExtension == "app" else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, _ in
            Task { @MainActor in
                NSApp.terminate(nil)
            }
        }
    }
}
