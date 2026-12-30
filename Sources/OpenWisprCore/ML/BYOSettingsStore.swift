import Foundation

/// Persists BYO endpoints/model names and their validated fingerprints in
/// `UserDefaults`. API keys NEVER touch UserDefaults — only the macOS Keychain.
public struct BYOSettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func key(_ suffix: String, _ provider: BYOProvider) -> String {
        "com.openwispr.byo.\(provider.rawValue).\(suffix)"
    }

    public var summarySelection: BYOProviderSelection {
        get { BYOProviderSelection(rawValue: defaults.string(forKey: AppPreferenceKeys.byoSummaryProvider) ?? "") ?? .local }
        nonmutating set { defaults.set(newValue.rawValue, forKey: AppPreferenceKeys.byoSummaryProvider) }
    }

    public var dictationSelection: BYOProviderSelection {
        get { BYOProviderSelection(rawValue: defaults.string(forKey: AppPreferenceKeys.byoDictationProvider) ?? "") ?? .local }
        nonmutating set { defaults.set(newValue.rawValue, forKey: AppPreferenceKeys.byoDictationProvider) }
    }

    public func endpoint(for provider: BYOProvider) -> String {
        defaults.string(forKey: key("endpoint", provider)) ?? provider.defaultEndpoint
    }

    public func setEndpoint(_ value: String, for provider: BYOProvider) {
        defaults.set(value, forKey: key("endpoint", provider))
    }

    public func modelName(for provider: BYOProvider) -> String {
        defaults.string(forKey: key("model", provider)) ?? provider.defaultModelName
    }

    public func setModelName(_ value: String, for provider: BYOProvider) {
        defaults.set(value, forKey: key("model", provider))
    }

    public func validatedEndpoint(for provider: BYOProvider) -> String? {
        defaults.string(forKey: key("validatedEndpoint", provider))
    }

    public func validatedModel(for provider: BYOProvider) -> String? {
        defaults.string(forKey: key("validatedModel", provider))
    }

    /// Marks a provider validated against the exact endpoint + model fingerprint.
    public func setValidated(provider: BYOProvider, endpoint: String, modelName: String) {
        defaults.set(endpoint, forKey: key("validatedEndpoint", provider))
        defaults.set(modelName, forKey: key("validatedModel", provider))
        defaults.set(true, forKey: key("validated", provider))
    }

    public func clearValidated(provider: BYOProvider) {
        defaults.removeObject(forKey: key("validatedEndpoint", provider))
        defaults.removeObject(forKey: key("validatedModel", provider))
        defaults.set(false, forKey: key("validated", provider))
    }

    /// A provider is active only when its current endpoint + model match a
    /// successful probe and (when required) a key exists in the Keychain.
    public func isProviderActive(_ provider: BYOProvider, keychain: any KeychainStore) -> Bool {
        guard defaults.bool(forKey: key("validated", provider)),
              let validatedEndpoint = validatedEndpoint(for: provider),
              let validatedModel = validatedModel(for: provider),
              validatedEndpoint == endpoint(for: provider),
              validatedModel == modelName(for: provider) else {
            return false
        }
        if provider.requiresAPIKey {
            return keychain.load(service: provider.keychainService, account: OptionalBYOClient.keychainAccount) != nil
        }
        return true
    }

    public func isSelectionActive(_ selection: BYOProviderSelection, keychain: any KeychainStore) -> Bool {
        guard let provider = selection.provider else { return false }
        return isProviderActive(provider, keychain: keychain)
    }

    public func config(for selection: BYOProviderSelection, keychain: any KeychainStore) -> BYOProviderConfig? {
        guard let provider = selection.provider, isProviderActive(provider, keychain: keychain) else { return nil }
        let keyData = keychain.load(service: provider.keychainService, account: OptionalBYOClient.keychainAccount)
        let apiKey = keyData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return BYOProviderConfig(
            provider: provider,
            endpoint: endpoint(for: provider),
            modelName: modelName(for: provider),
            apiKey: apiKey
        )
    }

    /// Honest privacy pill state: never `.localOnly` while a validated BYO provider is active.
    public func privacyStatus(keychain: any KeychainStore) -> PrivacyStatus {
        let summaryActive = isSelectionActive(summarySelection, keychain: keychain)
        let dictationActive = isSelectionActive(dictationSelection, keychain: keychain)
        if !summaryActive && !dictationActive { return .localOnly }
        return .byo(
            summaryProvider: summaryActive ? summarySelection.provider?.privacyLabel : nil,
            dictationProvider: dictationActive ? dictationSelection.provider?.privacyLabel : nil
        )
    }

    /// Removes all persisted BYO + preference keys (used by uninstall wipe).
    public func clearAll() {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("com.openwispr.") {
            defaults.removeObject(forKey: key)
        }
    }
}

/// Dictation cleanup router: validated BYO provider when enabled, otherwise local
/// `Qwen3-4B`; any BYO failure automatically falls back to local (REQ-017).
public final class BYODictationCleaner: DictationCleaning, @unchecked Sendable {
    private let client: OptionalBYOClient
    private let settings: BYOSettingsStore
    private let keychain: any KeychainStore
    private let localFallback: (any DictationCleaning)?
    private let logger = PrivacyLogger(category: .network)

    public init(
        client: OptionalBYOClient,
        settings: BYOSettingsStore,
        keychain: any KeychainStore,
        localFallback: (any DictationCleaning)?
    ) {
        self.client = client
        self.settings = settings
        self.keychain = keychain
        self.localFallback = localFallback
    }

    public func clean(rawText: String, dictionary: [DictionaryEntry]) async throws -> String {
        guard let config = settings.config(for: settings.dictationSelection, keychain: keychain) else {
            guard let localFallback else { throw DictationEngineError.modelsNotInstalled("Qwen3-4B 4-bit") }
            return try await localFallback.clean(rawText: rawText, dictionary: dictionary)
        }
        // A text rarely needs more tokens than it has bytes. Words would be too few for some languages and numbers.
        let maxTokens = max(32, rawText.utf8.count)
        let prompt = MLXQwenCleaner.cleanupPrompt(rawText: rawText, dictionary: dictionary)
        let fallback = localFallback
        let outcome = try await client.completeOrFallback(
            systemPrompt: MLXQwenCleaner.providerPrompt,
            userPrompt: prompt,
            maxTokens: maxTokens,
            config: config,
            requireComplete: true
        ) {
            guard let fallback else { throw DictationEngineError.modelsNotInstalled("Qwen3-4B 4-bit") }
            return try await fallback.clean(rawText: rawText, dictionary: dictionary)
        }
        if outcome.usedFallback {
            logger.log(.byoRequest, detail: "dictation fallback \(outcome.fallbackReason ?? "unknown")")
        }
        return outcome.text
    }

    public func prepare(dictionary: [DictionaryEntry]) async {
        // The provider does the cleanup; the local model loads only if the provider fails.
        guard settings.config(for: settings.dictationSelection, keychain: keychain) == nil else { return }
        await localFallback?.prepare(dictionary: dictionary)
    }

    public func unloadIfIdle() async {
        await localFallback?.unloadIfIdle()
    }
}
