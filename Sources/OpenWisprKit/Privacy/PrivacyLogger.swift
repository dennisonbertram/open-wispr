import Foundation
import os

/// Static log event names. Dynamic detail is always passed with `privacy: .private`
/// and never includes transcripts, dictated text, clipboard bytes, or API keys (REQ-019).
public enum PrivacyEvent: String, Sendable {
    case appLaunched = "app_launched"
    case databaseOpened = "database_opened"
    case migrationBackup = "migration_backup"
    case recoveryBannerShown = "recovery_banner_shown"
    case onboardingStep = "onboarding_step"
    case modelDownload = "model_download"
    case hotkeyState = "hotkey_state"
    case insertionOutcome = "insertion_outcome"
    case audioEngine = "audio_engine"
    case meeting = "meeting"
    case meetingDetection = "meeting_detection"
    case inference = "inference"
    case byoRequest = "byo_request"
    case settingsChange = "settings_change"
    case wipe = "wipe"
}

public enum PrivacyCategory: String, Sendable {
    case app
    case storage
    case onboarding
    case hotkey
    case insertion
    case audio
    case meeting
    case ml
    case network
    case settings
}

/// Strict `.private` `os.Logger` wrapper. Only static event names are logged as
/// `.public`; optional detail is emitted with `privacy: .private`.
public struct PrivacyLogger: Sendable {
    public static let subsystem = "com.openwispr.app"

    private let logger: Logger
    public let category: PrivacyCategory

    public init(subsystem: String = PrivacyLogger.subsystem, category: PrivacyCategory) {
        self.logger = Logger(subsystem: subsystem, category: category.rawValue)
        self.category = category
    }

    public func log(_ event: PrivacyEvent, detail: String? = nil) {
        if let detail {
            logger.debug("\(event.rawValue, privacy: .public) \(detail, privacy: .private)")
        } else {
            logger.debug("\(event.rawValue, privacy: .public)")
        }
    }

    /// Test-visible shape of what is emitted publicly: only the static event name.
    public static func publicMessage(for event: PrivacyEvent) -> String {
        event.rawValue
    }
}
