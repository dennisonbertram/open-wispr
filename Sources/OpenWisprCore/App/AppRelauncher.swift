import AppKit

/// Relaunches the packaged `.app` so macOS re-reads TCC permissions (Input
/// Monitoring / Accessibility grants only take effect for a newly launched process).
@MainActor
public enum AppRelauncher {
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
