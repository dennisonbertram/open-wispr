import Foundation

/// Shared `UserDefaults` keys for app preferences (used by onboarding, settings & workspace).
public enum AppPreferenceKeys {
    public static let onboardingComplete = "com.openwispr.onboardingComplete"
    public static let instantAutoStart = "com.openwispr.instantAutoStart"
    public static let rawASROnly = "com.openwispr.rawASROnly"
    /// Set when Setup, not the user, turned cleanup off because Light has no cleanup model.
    public static let rawASRSetBySetup = "com.openwispr.rawASRSetBySetup"
    public static let obsidianFolder = "com.openwispr.obsidianFolder"
    public static let activationMode = "com.openwispr.activationMode"
    public static let primaryPTTKey = "com.openwispr.primaryPTTKey"
    public static let secondaryPTTKey = "com.openwispr.secondaryPTTKey"
    public static let pasteRestoreDelayMs = "com.openwispr.pasteRestoreDelayMs"
    public static let audioRetentionPolicy = "com.openwispr.audioRetentionPolicy"
    public static let preferBuiltInMic = "com.openwispr.preferBuiltInMic"
    public static let hideFlowBarDuringScreenShare = "com.openwispr.hideFlowBarDuringScreenShare"
    public static let byoSummaryProvider = "com.openwispr.byo.summaryProvider"
    public static let byoDictationProvider = "com.openwispr.byo.dictationProvider"
    public static let byoModelName = "com.openwispr.byo.modelName"
    public static let byoEndpointURL = "com.openwispr.byo.endpointURL"
    public static let onboardingSkipped = "com.openwispr.onboardingSkipped"
}
