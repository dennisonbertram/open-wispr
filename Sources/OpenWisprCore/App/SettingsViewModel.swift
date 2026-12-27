import AVFoundation
import Combine
import Foundation

/// Testable view model for `VIEW-06` Settings (REQ-016, REQ-017).
@MainActor
public final class SettingsViewModel: ObservableObject {
    // Shortcuts & Dictation
    @Published public var activationMode: ActivationMode
    @Published public var primaryKey: PTTKey
    @Published public var secondaryKey: PTTKey?
    @Published public var pasteRestoreDelayMs: Int
    @Published public var instantAutoStart: Bool
    @Published public var hideFlowBarDuringScreenShare: Bool

    // Audio & Microphones
    @Published public var preferBuiltInMicForPTT: Bool
    @Published public var audioRetention: AudioRetentionPolicy
    @Published public var micPriorityOrder: [String] = []

    // AI Processing & Optional BYO API
    @Published public var rawASROnly: Bool
    @Published public var summaryProviderSelection: BYOProviderSelection
    @Published public var dictationProviderSelection: BYOProviderSelection
    @Published public var editingProvider: BYOProvider = .anthropic
    @Published public var byoEndpoint: String = ""
    @Published public var byoModelName: String = ""
    @Published public var byoAPIKey: String = ""
    @Published public var byoValidationMessage: String?
    @Published public var byoValidationSucceeded = false
    @Published public var isValidatingBYO = false
    @Published public var privacyStatus: PrivacyStatus = .localOnly

    // Privacy, Retention & Storage
    @Published public var obsidianFolder: String
    @Published public var savedVoiceprints: [Voiceprint] = []
    @Published public var footprintBytes: Int64 = 0
    @Published public var showWipeConfirmation = false
    @Published public var lastWipeSummary: WipeSummary?
    @Published public var errorMessage: String?

    public let dataRoot: URL
    public let keychain: any KeychainStore
    public let settingsStore: BYOSettingsStore
    public let client: OptionalBYOClient
    public let defaults: UserDefaults
    public let launchAtLogin: any LaunchAtLoginControlling
    public let meetExtension: MeetExtension?
    @Published public private(set) var meetNamesOn = false
    @Published public private(set) var meetNamesError: String?

    private let database: DatabaseManager?
    private let uninstallService: UninstallService
    private let onHotkeysChanged: (HotkeyConfiguration) -> Void
    private let onPreferencesChanged: () -> Void
    private let onWipeWillBegin: () -> Void
    private let onWipeCompleted: (WipeSummary) -> Void
    private let logger = PrivacyLogger(category: .settings)

    public init(
        database: DatabaseManager?,
        keychain: any KeychainStore = SystemKeychainStore(),
        settingsStore: BYOSettingsStore = BYOSettingsStore(),
        defaults: UserDefaults = .standard,
        dataRoot: URL = DatabaseManager.defaultDataDirectory(),
        client: OptionalBYOClient? = nil,
        launchAtLogin: (any LaunchAtLoginControlling)? = nil,
        meetExtension: MeetExtension? = nil,
        onHotkeysChanged: @escaping (HotkeyConfiguration) -> Void = { _ in },
        onPreferencesChanged: @escaping () -> Void = {},
        onWipeWillBegin: @escaping () -> Void = {},
        onWipeCompleted: @escaping (WipeSummary) -> Void = { _ in }
    ) {
        self.database = database
        self.keychain = keychain
        self.settingsStore = settingsStore
        self.defaults = defaults
        self.dataRoot = dataRoot
        self.client = client ?? OptionalBYOClient(keychain: keychain)
        let resolvedLaunchAtLogin: any LaunchAtLoginControlling = launchAtLogin ?? SystemLaunchAtLogin()
        self.launchAtLogin = resolvedLaunchAtLogin
        self.meetExtension = meetExtension
        self.onHotkeysChanged = onHotkeysChanged
        self.onPreferencesChanged = onPreferencesChanged
        self.onWipeWillBegin = onWipeWillBegin
        self.onWipeCompleted = onWipeCompleted

        self.activationMode = ActivationMode(rawValue: defaults.string(forKey: AppPreferenceKeys.activationMode) ?? "") ?? .hold
        let storedPrimary = PTTKey(rawValue: defaults.string(forKey: AppPreferenceKeys.primaryPTTKey) ?? "") ?? .fn
        self.primaryKey = storedPrimary
        if let rawSecondary = defaults.string(forKey: AppPreferenceKeys.secondaryPTTKey),
           let secondary = PTTKey(rawValue: rawSecondary), secondary != storedPrimary {
            self.secondaryKey = secondary
        } else {
            self.secondaryKey = nil
        }
        let storedDelay = (defaults.object(forKey: AppPreferenceKeys.pasteRestoreDelayMs) as? Int) ?? HotkeyConfiguration.defaultRestoreDelayMs
        self.pasteRestoreDelayMs = HotkeyConfiguration.clampRestoreDelay(storedDelay)
        self.instantAutoStart = defaults.bool(forKey: AppPreferenceKeys.instantAutoStart)
        self.hideFlowBarDuringScreenShare = defaults.bool(forKey: AppPreferenceKeys.hideFlowBarDuringScreenShare)
        self.preferBuiltInMicForPTT = defaults.bool(forKey: AppPreferenceKeys.preferBuiltInMic)
        self.audioRetention = AudioRetentionPolicy.current(defaults: defaults)
        self.rawASROnly = defaults.bool(forKey: AppPreferenceKeys.rawASROnly)
        self.summaryProviderSelection = settingsStore.summarySelection
        self.dictationProviderSelection = settingsStore.dictationSelection
        self.obsidianFolder = defaults.string(forKey: AppPreferenceKeys.obsidianFolder) ?? ""

        self.uninstallService = UninstallService(
            dataRoot: dataRoot,
            keychain: keychain,
            defaults: defaults,
            launchAtLogin: resolvedLaunchAtLogin,
            database: database,
            bundleIdentifier: defaults === UserDefaults.standard ? Bundle.main.bundleIdentifier : nil,
            meetExtension: meetExtension
        )
        refresh()
    }

    // MARK: - Refresh

    public func refresh() {
        loadProviderEditor()
        savedVoiceprints = (try? database?.voiceprints()) ?? []
        refreshPrivacyStatus()
        meetNamesOn = meetExtension?.isSetUp ?? false
        loadInputDevices()
        footprintBytes = uninstallService.computeFootprintBytes()
    }

    // MARK: - Google Meet names

    /// Connects Chrome to this app. Returns the folder that the user loads in Chrome.
    public func setUpMeetNames() -> URL? {
        defer { meetNamesOn = meetExtension?.isSetUp ?? false }
        do {
            try meetExtension?.setUp()
            meetNamesError = nil
            return meetExtension?.folder
        } catch {
            meetNamesError = "Couldn’t connect Chrome: \(error.localizedDescription)"
            return nil
        }
    }

    public func turnOffMeetNames() {
        defer { meetNamesOn = meetExtension?.isSetUp ?? false }
        do {
            try meetExtension?.turnOff()
            meetNamesError = nil
        } catch {
            meetNamesError = "Couldn’t turn off Google Meet names: \(error.localizedDescription)"
        }
    }

    public func refreshPrivacyStatus() {
        privacyStatus = settingsStore.privacyStatus(keychain: keychain)
    }

    public var footprintLabel: String {
        ByteCountFormatter.string(fromByteCount: footprintBytes, countStyle: .decimal)
    }

    public var isAltGrWarningVisible: Bool {
        primaryKey.isISOAltGrRisk || secondaryKey?.isISOAltGrRisk == true
    }

    // MARK: - Shortcuts & Dictation

    public var hotkeyConfiguration: HotkeyConfiguration {
        HotkeyConfiguration(
            activationMode: activationMode,
            primaryKey: primaryKey,
            secondaryKey: secondaryKey,
            pasteRestoreDelayMs: pasteRestoreDelayMs,
            shortTapThresholdMs: HotkeyConfiguration.defaultShortTapThresholdMs,
            copyLastShortcutEnabled: true
        )
    }

    private func persistHotkeyConfiguration() {
        defaults.set(activationMode.rawValue, forKey: AppPreferenceKeys.activationMode)
        defaults.set(primaryKey.rawValue, forKey: AppPreferenceKeys.primaryPTTKey)
        if let secondaryKey {
            defaults.set(secondaryKey.rawValue, forKey: AppPreferenceKeys.secondaryPTTKey)
        } else {
            defaults.removeObject(forKey: AppPreferenceKeys.secondaryPTTKey)
        }
        defaults.set(pasteRestoreDelayMs, forKey: AppPreferenceKeys.pasteRestoreDelayMs)
        let config = hotkeyConfiguration
        onHotkeysChanged(config)
        onPreferencesChanged()
    }

    public func setActivationMode(_ mode: ActivationMode) {
        activationMode = mode
        persistHotkeyConfiguration()
    }

    public func setPrimaryKey(_ key: PTTKey) {
        primaryKey = key
        if secondaryKey == key { secondaryKey = nil }
        persistHotkeyConfiguration()
    }

    public func setSecondaryKey(_ key: PTTKey?) {
        if let key, key == primaryKey {
            secondaryKey = nil
        } else {
            secondaryKey = key
        }
        persistHotkeyConfiguration()
    }

    public func setPasteRestoreDelay(_ milliseconds: Int) {
        pasteRestoreDelayMs = HotkeyConfiguration.clampRestoreDelay(milliseconds)
        persistHotkeyConfiguration()
    }

    public func setInstantAutoStart(_ enabled: Bool) {
        instantAutoStart = enabled
        defaults.set(enabled, forKey: AppPreferenceKeys.instantAutoStart)
        onPreferencesChanged()
    }

    public func setHideFlowBarDuringScreenShare(_ enabled: Bool) {
        hideFlowBarDuringScreenShare = enabled
        defaults.set(enabled, forKey: AppPreferenceKeys.hideFlowBarDuringScreenShare)
        onPreferencesChanged()
    }

    public func setRawASROnly(_ enabled: Bool) {
        rawASROnly = enabled
        defaults.set(enabled, forKey: AppPreferenceKeys.rawASROnly)
        defaults.removeObject(forKey: AppPreferenceKeys.rawASRSetBySetup)
        onPreferencesChanged()
    }

    // MARK: - Audio

    public func setPreferBuiltInMic(_ enabled: Bool) {
        preferBuiltInMicForPTT = enabled
        defaults.set(enabled, forKey: AppPreferenceKeys.preferBuiltInMic)
        onPreferencesChanged()
    }

    public func setAudioRetention(_ policy: AudioRetentionPolicy) {
        audioRetention = policy
        AudioRetentionPolicy.set(policy, defaults: defaults)
        onPreferencesChanged()
    }

    public func loadInputDevices() {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        let available = discovery.devices.map(\.localizedName)
        var ordered: [String] = []
        for name in available {
            if !ordered.contains(name) { ordered.append(name) }
        }
        micPriorityOrder = ordered
    }

    public func moveMicDevice(at index: Int, offset: Int) {
        let target = index + offset
        guard micPriorityOrder.indices.contains(index), micPriorityOrder.indices.contains(target) else { return }
        micPriorityOrder.swapAt(index, target)
        defaults.set(micPriorityOrder, forKey: "com.openwispr.micPriorityOrder")
        onPreferencesChanged()
    }

    // MARK: - BYO provider editing & validation

    public func selectEditingProvider(_ provider: BYOProvider) {
        editingProvider = provider
        loadProviderEditor()
    }

    public func loadProviderEditor() {
        byoEndpoint = settingsStore.endpoint(for: editingProvider)
        byoModelName = settingsStore.modelName(for: editingProvider)
        byoAPIKey = ""
        byoValidationMessage = nil
        byoValidationSucceeded = false
    }

    public func updateBYOEndpoint(_ value: String) {
        byoEndpoint = value
        settingsStore.setEndpoint(value, for: editingProvider)
        invalidateValidation()
    }

    public func updateBYOModelName(_ value: String) {
        byoModelName = value
        settingsStore.setModelName(value, for: editingProvider)
        invalidateValidation()
    }

    public func updateBYOAPIKey(_ value: String) {
        byoAPIKey = value
        byoValidationSucceeded = false
        byoValidationMessage = nil
    }

    private func invalidateValidation() {
        settingsStore.clearValidated(provider: editingProvider)
        byoValidationSucceeded = false
        byoValidationMessage = nil
        refreshPrivacyStatus()
        onPreferencesChanged()
    }

    public func setSummaryProviderSelection(_ selection: BYOProviderSelection) {
        summaryProviderSelection = selection
        settingsStore.summarySelection = selection
        refreshPrivacyStatus()
        onPreferencesChanged()
    }

    public func setDictationProviderSelection(_ selection: BYOProviderSelection) {
        dictationProviderSelection = selection
        settingsStore.dictationSelection = selection
        refreshPrivacyStatus()
        onPreferencesChanged()
    }

    /// Validates endpoint/model/key locally, probes with a 1-token `"ping"`, and
    /// only then persists the API key to Keychain and activates the provider.
    @discardableResult
    public func validateAndSaveBYO() async -> BYOValidationResult {
        guard !isValidatingBYO else { return .failure(message: "Validation already in progress.") }
        let provider = editingProvider
        let endpoint = byoEndpoint
        let modelName = byoModelName
        let apiKey = byoAPIKey
        isValidatingBYO = true
        byoValidationMessage = nil
        byoValidationSucceeded = false
        let result = await client.validateAndSave(provider: provider, endpoint: endpoint, modelName: modelName, apiKey: apiKey)
        isValidatingBYO = false
        switch result {
        case let .success(validatedProvider, message):
            settingsStore.setValidated(provider: validatedProvider, endpoint: endpoint, modelName: modelName)
            if summaryProviderSelection == .local && dictationProviderSelection == .local {
                summaryProviderSelection = BYOProviderSelection(provider: validatedProvider)
                settingsStore.summarySelection = summaryProviderSelection
            }
            byoValidationSucceeded = true
            byoValidationMessage = message
            byoAPIKey = ""
            refreshPrivacyStatus()
            onPreferencesChanged()
        case let .failure(message):
            byoValidationSucceeded = false
            byoValidationMessage = message
            refreshPrivacyStatus()
        }
        return result
    }

    // MARK: - Storage, voiceprints & wipe

    public func setObsidianFolder(_ path: String) {
        obsidianFolder = path
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            defaults.removeObject(forKey: AppPreferenceKeys.obsidianFolder)
        } else {
            defaults.set(trimmed, forKey: AppPreferenceKeys.obsidianFolder)
        }
        onPreferencesChanged()
    }

    public func clearObsidianFolder() {
        setObsidianFolder("")
    }

    public func forgetVoiceprint(id: String) {
        try? database?.deleteVoiceprint(id: id)
        savedVoiceprints = (try? database?.voiceprints()) ?? []
        onPreferencesChanged()
    }

    public func computeFootprint() {
        footprintBytes = uninstallService.computeFootprintBytes()
    }

    public func requestWipe() {
        computeFootprint()
        showWipeConfirmation = true
    }

    public func cancelWipe() {
        showWipeConfirmation = false
    }

    /// Performs the confirmed Uninstall / Wipe All Data and reports the summary.
    @discardableResult
    public func confirmWipe() -> WipeSummary? {
        showWipeConfirmation = false
        do {
            // Stop capture/engines and close audio BEFORE any files are deleted.
            onWipeWillBegin()
            let summary = try uninstallService.wipe()
            lastWipeSummary = summary
            errorMessage = nil
            savedVoiceprints = []
            footprintBytes = 0
            privacyStatus = .localOnly
            logger.log(.wipe, detail: "wipe complete")
            onWipeCompleted(summary)
            return summary
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }
}
