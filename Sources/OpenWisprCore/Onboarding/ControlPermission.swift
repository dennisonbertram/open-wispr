import ApplicationServices
import Foundation

/// Accessibility state on macOS 27.3+, where Accessibility moved under
/// System Settings → Privacy & Security → System & App Protection Override.
///
/// Apps listed there can be set to “Choose Apps” (allowlist) or
/// “Control your entire Mac and all apps”. In the Choose Apps state
/// `AXIsProcessTrusted()` is true, but global synthetic key/paste events are
/// blocked (`CGPreflightPostEventAccess()` is false). Checking trust for the
/// wildcard target bundle `"*"` returns true only for the full all-apps override
/// (verified approach from VoiceInk PR #1096).
public enum ControlPermissionStatus: Equatable, Sendable {
    case granted
    case chosenAppsOnly
    case notGranted
}

public enum ControlPermission {
    /// True on macOS 27.3 and later, where Accessibility lives under
    /// “System & App Protection Override”.
    public static var usesProtectionOverride: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
        )
    }

    /// Pure mapping used by `status` and tests.
    public static func resolve(
        usesOverride: Bool,
        axTrusted: Bool,
        trustedForAllApps: Bool
    ) -> ControlPermissionStatus {
        guard axTrusted else { return .notGranted }
        if usesOverride && !trustedForAllApps { return .chosenAppsOnly }
        return .granted
    }

    /// Live status for the current process.
    public static var status: ControlPermissionStatus {
        let axTrusted = AXIsProcessTrusted()
        let trustedForAllApps = AXIsProcessTrustedWithOptions(
            ["AXTrustedCheckOptionTargetBundleIdentifier": "*"] as CFDictionary
        )
        return resolve(
            usesOverride: usesProtectionOverride,
            axTrusted: axTrusted,
            trustedForAllApps: trustedForAllApps
        )
    }

    /// Pure mapping used by `settingsName` and tests.
    public static func settingsName(usesOverride: Bool) -> String {
        usesOverride ? "System & App Protection Override" : "Accessibility"
    }

    /// Name of the System Settings pane/term shown to the user.
    public static var settingsName: String {
        settingsName(usesOverride: usesProtectionOverride)
    }

    /// True when dictation text can only be inserted into the allowlisted apps
    /// (Choose Apps) and global synthetic paste/key events are blocked.
    public static var requiresScopedPosting: Bool {
        status == .chosenAppsOnly
    }

    /// One-line summary shown above the structured guidance for the Choose Apps state.
    public static let limitedSummary: String =
        "Puts your words at the cursor in other apps."

    /// Heading above the numbered guidance steps.
    public static let guidanceHeading: String = "How to change it"

    /// Structured, ordered steps shown in the tinted guidance callout.
    public static let guidanceSteps: [ControlPermissionStep] = [
        ControlPermissionStep(
            id: 1,
            text: "Open System Settings → Privacy & Security → System & App Protection Override."
        ),
        ControlPermissionStep(
            id: 2,
            text: "If OpenWispr is in the list, select it and click −. Then click + and add it again."
        ),
        ControlPermissionStep(
            id: 3,
            text: "Click “Override System Protections”. With “Choose Apps”, the shortcut and pasting may not work."
        ),
        ControlPermissionStep(
            id: 4,
            text: "Restart OpenWispr."
        )
    ]

    /// Concise, actionable instructions for the Choose Apps state. Shown inline
    /// in onboarding and settings (not hidden behind a tooltip). Derived from
    /// `guidanceSteps` so the prose and the rendered steps never drift apart.
    public static let guidance: String =
        guidanceSteps.map(\.text).joined(separator: " ")
}

/// One numbered step of the Choose Apps / limited-permission guidance.
public struct ControlPermissionStep: Equatable, Sendable, Identifiable {
    public let id: Int
    public let text: String

    public init(id: Int, text: String) {
        self.id = id
        self.text = text
    }
}

