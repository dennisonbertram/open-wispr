import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import EventKit
import Foundation

/// The five macOS TCC permissions tracked by onboarding (REQ-001 / REQ-018).
public enum PermissionKind: String, CaseIterable, Identifiable, Sendable {
    case microphone
    case inputMonitoring
    case accessibility
    case systemAudio
    case calendar

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .microphone: return "Microphone"
        case .inputMonitoring: return "Input Monitoring"
        case .accessibility: return ControlPermission.settingsName
        case .systemAudio: return "System Audio Recording"
        case .calendar: return "Calendar"
        }
    }

    public var isCore: Bool {
        switch self {
        case .microphone, .inputMonitoring, .accessibility: return true
        case .systemAudio, .calendar: return false
        }
    }

    /// Service name accepted by `tccutil reset <service> <bundle>`.
    public var tccutilServiceName: String {
        switch self {
        case .microphone: return "Microphone"
        case .inputMonitoring: return "ListenEvent"
        case .accessibility: return "Accessibility"
        case .systemAudio: return "AudioCapture"
        case .calendar: return "Calendar"
        }
    }

    public var settingsDeepLink: URL {
        let anchor: String
        switch self {
        case .microphone: anchor = "Privacy_Microphone"
        case .inputMonitoring: anchor = "Privacy_ListenEvent"
        case .accessibility: anchor = "Privacy_Accessibility"
        case .systemAudio: anchor = "Privacy_AudioCapture"
        case .calendar: anchor = "Privacy_Calendars"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    }
}

public enum PermissionState: String, Equatable, Sendable {
    case unknown
    case notDetermined
    case denied
    case restricted
    case granted
    /// Accessibility is on, but macOS 27.3+ only allows the app to control the
    /// apps in its allowlist (Choose Apps under System & App Protection
    /// Override). Global synthetic key/paste events are blocked.
    case limited

    public var isGranted: Bool { self == .granted }
}

/// Snapshot of TCC preflight checks taken at launch and on onboarding refreshes.
public struct TCCPreflightResult: Equatable, Sendable {
    public var microphone: PermissionState
    public var inputMonitoring: PermissionState
    public var accessibility: PermissionState
    public var systemAudio: PermissionState
    public var calendar: PermissionState

    public init(
        microphone: PermissionState = .unknown,
        inputMonitoring: PermissionState = .unknown,
        accessibility: PermissionState = .unknown,
        systemAudio: PermissionState = .unknown,
        calendar: PermissionState = .unknown
    ) {
        self.microphone = microphone
        self.inputMonitoring = inputMonitoring
        self.accessibility = accessibility
        self.systemAudio = systemAudio
        self.calendar = calendar
    }

    public func state(for kind: PermissionKind) -> PermissionState {
        switch kind {
        case .microphone: return microphone
        case .inputMonitoring: return inputMonitoring
        case .accessibility: return accessibility
        case .systemAudio: return systemAudio
        case .calendar: return calendar
        }
    }

    /// Only the permissions actually broken/not granted (used to name affected
    /// permissions in the launch recovery banner, REQ-018).
    public var brokenPermissions: [PermissionKind] {
        var broken: [PermissionKind] = []
        if microphone != .granted { broken.append(.microphone) }
        if inputMonitoring != .granted { broken.append(.inputMonitoring) }
        if accessibility != .granted { broken.append(.accessibility) }
        return broken
    }

    public var isHealthy: Bool {
        brokenPermissions.isEmpty
    }

    /// Number of granted core permissions (0...3) for the `0 / 3 steps checked` label.
    public var coreGrantedCount: Int {
        PermissionKind.allCases.filter(\.isCore).filter { state(for: $0) == .granted }.count
    }
}

/// Recovery copy + deep links for broken TCC permissions (REQ-018).
public enum PermissionRecoveryGuide {
    /// Copyable `tccutil reset` commands naming only the affected permissions.
    public static func tccutilResetHint(for permissions: [PermissionKind]) -> String {
        let unique = permissions.reduce(into: [PermissionKind]()) { result, kind in
            if !result.contains(kind) { result.append(kind) }
        }
        guard !unique.isEmpty else { return "" }
        return unique
            .map { "tccutil reset \($0.tccutilServiceName) com.openwispr.app" }
            .joined(separator: " && ")
    }

    public static func settingsDeepLink(for kind: PermissionKind) -> URL {
        kind.settingsDeepLink
    }
}

public protocol PermissionsProviding: Sendable {
    func currentStatus() -> TCCPreflightResult
    func requestMicrophone() async -> Bool
    func requestInputMonitoring() -> Bool
    func requestAccessibility(prompt: Bool) -> Bool
    func requestCalendar() async -> Bool
    func openSystemSettings(for kind: PermissionKind)
}

/// Live TCC permission checks using AVFoundation, CoreGraphics, ApplicationServices,
/// EventKit, and AppKit.
public struct SystemPermissionsService: PermissionsProviding {
    public init() {}

    public func currentStatus() -> TCCPreflightResult {
        let mic: PermissionState
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: mic = .granted
        case .notDetermined: mic = .notDetermined
        case .denied: mic = .denied
        case .restricted: mic = .restricted
        @unknown default: mic = .unknown
        }

        let inputMonitoring: PermissionState = CGPreflightListenEventAccess() ? .granted : .denied
        let accessibility: PermissionState
        switch ControlPermission.status {
        case .granted: accessibility = .granted
        case .chosenAppsOnly: accessibility = .limited
        case .notGranted: accessibility = .denied
        }

        let calendar: PermissionState
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess, .authorized: calendar = .granted
        case .notDetermined: calendar = .notDetermined
        case .denied: calendar = .denied
        case .restricted: calendar = .restricted
        case .writeOnly: calendar = .denied
        @unknown default: calendar = .unknown
        }

        // macOS has no preflight API for System Audio Recording: it is verified
        // empirically by the CoreAudio self-tap chime (REQ-001).
        return TCCPreflightResult(
            microphone: mic,
            inputMonitoring: inputMonitoring,
            accessibility: accessibility,
            systemAudio: .notDetermined,
            calendar: calendar
        )
    }

    public func requestMicrophone() async -> Bool {
        await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    public func requestInputMonitoring() -> Bool {
        CGRequestListenEventAccess()
    }

    public func requestAccessibility(prompt: Bool) -> Bool {
        // macOS 27.3+: Accessibility lives under System & App Protection Override.
        // The legacy AX prompt doesn't surface the right pane reliably and can
        // produce a false “trusted” result under Choose Apps, so never prompt
        // blindly — either report full (all-apps) access or open the pane.
        if ControlPermission.usesProtectionOverride {
            switch ControlPermission.status {
            case .granted:
                return true
            case .chosenAppsOnly, .notGranted:
                // Shows no dialog, but asks macOS to list OpenWispr under Recently Requested.
                _ = CGRequestPostEventAccess()
                openSystemSettings(for: .accessibility)
                return false
            }
        }
        let options = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        return trusted && ControlPermission.status == .granted
    }

    public func requestCalendar() async -> Bool {
        let store = EKEventStore()
        do {
            return try await store.requestFullAccessToEvents()
        } catch {
            return false
        }
    }

    public func openSystemSettings(for kind: PermissionKind) {
        let url = kind.settingsDeepLink
        DispatchQueue.main.async {
            NSWorkspace.shared.open(url)
        }
    }
}
