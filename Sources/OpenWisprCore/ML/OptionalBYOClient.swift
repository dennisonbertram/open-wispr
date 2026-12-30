import Foundation
import os

public struct BYOFallbackOutcome: Equatable, Sendable {
    public let text: String
    public let usedFallback: Bool
    public let fallbackReason: String?
    public let providerLabel: String

    public init(text: String, usedFallback: Bool, fallbackReason: String?, providerLabel: String) {
        self.text = text
        self.usedFallback = usedFallback
        self.fallbackReason = fallbackReason
        self.providerLabel = providerLabel
    }
}

public enum BYOValidationResult: Equatable, Sendable {
    case success(provider: BYOProvider, message: String)
    case failure(message: String)

    public var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }

    public var message: String {
        switch self {
        case let .success(_, message): return message
        case let .failure(message): return message
        }
    }
}

/// Optional user-configured BYO LLM client (`REQ-017`).
///
/// * Disabled by default (`0 bytes` outbound unless locally validated + enabled).
/// * Validates via a 1-token `"ping"` probe before saving the key to Keychain.
/// * Timeout 20 s for each try (Ask and summaries: 20 s of silence, 5 minutes for each try), 0 retries
///   on 401/403, 1 backoff (1 s) retry on 429/5xx, and any terminal error
///   falls back to the local `Qwen3-4B` generator.
public final class OptionalBYOClient: @unchecked Sendable {
    public static let probeTimeout: TimeInterval = 10
    public static let requestTimeout: TimeInterval = 20
    /// A long answer or summary arrives in one piece and can take minutes while the server keeps the connection open.
    public static let longRequestTimeout: TimeInterval = 300
    public static let retryBackoff: TimeInterval = 1.0
    public static let keychainAccount = "apiKey"

    public let transport: any BYOTransport
    public let keychain: any KeychainStore
    private let sleep: @Sendable (TimeInterval) async -> Void
    private let logger = PrivacyLogger(category: .network)

    public init(
        transport: any BYOTransport = URLSessionBYOTransport(),
        keychain: any KeychainStore = SystemKeychainStore(),
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { seconds in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) {
        self.transport = transport
        self.keychain = keychain
        self.sleep = sleep
    }

    public static func keychainService(for provider: BYOProvider) -> String {
        provider.keychainService
    }

    // MARK: Keychain

    public func loadAPIKey(for provider: BYOProvider) -> String? {
        guard let data = keychain.load(service: provider.keychainService, account: Self.keychainAccount) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func saveAPIKey(_ key: String, for provider: BYOProvider) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try keychain.delete(service: provider.keychainService, account: Self.keychainAccount)
        } else {
            try keychain.save(data: Data(trimmed.utf8), service: provider.keychainService, account: Self.keychainAccount)
        }
    }

    @discardableResult
    public func deleteAPIKey(for provider: BYOProvider) -> Bool {
        (try? keychain.delete(service: provider.keychainService, account: Self.keychainAccount)) != nil
    }

    @discardableResult
    public func deleteAllAPIKeys() -> Int {
        var removed = 0
        for provider in BYOProvider.allCases {
            removed += (try? keychain.deleteAll(service: provider.keychainService)) ?? 0
        }
        return removed
    }

    // MARK: Validate & save (1-token probe)

    public func validateAndSave(
        provider: BYOProvider,
        endpoint: String,
        modelName: String,
        apiKey: String
    ) async -> BYOValidationResult {
        switch BYOEndpointValidator.validate(endpoint) {
        case let .invalid(reason):
            return .failure(message: reason)
        case let .valid(_, isLoopback):
            if provider == .ollama, !isLoopback {
                return .failure(message: "Local Ollama endpoints must use localhost, 127.0.0.1, or [::1].")
            }
        }
        let trimmedModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let modelError = BYOEndpointValidator.validateModelName(trimmedModel) {
            return .failure(message: modelError)
        }
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if provider.requiresAPIKey, trimmedKey.isEmpty {
            return .failure(message: "Enter an API key before saving. API keys are stored only in the macOS Keychain.")
        }
        let config = BYOProviderConfig(provider: provider, endpoint: endpoint, modelName: trimmedModel, apiKey: trimmedKey)
        do {
            let request = try BYORequestBuilder.build(
                config: config,
                systemPrompt: nil,
                messages: [BYOChatMessage(role: "user", content: "ping")],
                maxTokens: 1
            )
            logger.log(.byoRequest, detail: "probe \(provider.rawValue)")
            let (data, response) = try await transport.send(request, timeout: Self.probeTimeout)
            switch response.statusCode {
            case 200...299:
                guard BYORequestBuilder.isReply(provider: provider, data: data) else {
                    return .failure(message: "The endpoint answered, but not like \(provider.title). Check the URL.")
                }
                do {
                    try saveAPIKey(trimmedKey, for: provider)
                } catch {
                    return .failure(message: "Validated, but saving to the Keychain failed: \(error.localizedDescription)")
                }
                return .success(provider: provider, message: "\(provider.title) works." + (trimmedKey.isEmpty ? "" : " Your key is saved in the Keychain."))
            case 401, 403:
                return .failure(message: "Authentication failed (HTTP \(response.statusCode)). Check the API key.")
            case 429:
                return .failure(message: "Provider rate limited the probe (HTTP 429). Try again shortly.")
            default:
                return .failure(message: "Probe failed with HTTP \(response.statusCode).")
            }
        } catch let error as BYOClientError {
            return .failure(message: error.localizedDescription)
        } catch let error as URLError where error.code == .timedOut {
            return .failure(message: "The provider didn't respond within 10 seconds.")
        } catch {
            return .failure(message: "Couldn't reach the endpoint: \(error.localizedDescription)")
        }
    }

    // MARK: Chat with local fallback

    private static func error(forStatus status: Int) -> BYOClientError {
        switch status {
        case 401, 403: return .unauthorized(status: status)
        case 429: return .rateLimited(status: status)
        case 500...599: return .server(status: status)
        default: return .http(status: status)
        }
    }

    /// Sends a chat completion; on any terminal failure falls back to the local model.
    /// With `requireComplete`, a reply cut off at `maxTokens` is a failure too.
    public func completeOrFallback(
        systemPrompt: String?,
        userPrompt: String,
        maxTokens: Int,
        config: BYOProviderConfig,
        timeout: TimeInterval = OptionalBYOClient.requestTimeout,
        requireComplete: Bool = false,
        localFallback: @Sendable () async throws -> String
    ) async throws -> BYOFallbackOutcome {
        let label = config.provider.title
        do {
            let text = try await chat(
                systemPrompt: systemPrompt, userPrompt: userPrompt, maxTokens: maxTokens, config: config,
                timeout: timeout, requireComplete: requireComplete
            )
            logger.log(.byoRequest, detail: "ok \(config.provider.rawValue)")
            return BYOFallbackOutcome(text: text, usedFallback: false, fallbackReason: nil, providerLabel: label)
        } catch {
            let reason = (error as? BYOClientError)?.fallbackReason ?? "network unavailable"
            logger.log(.byoRequest, detail: "fallback \(config.provider.rawValue)")
            let local = try await localFallback()
            return BYOFallbackOutcome(text: local, usedFallback: true, fallbackReason: reason, providerLabel: label)
        }
    }

    private func chat(
        systemPrompt: String?, userPrompt: String, maxTokens: Int, config: BYOProviderConfig,
        timeout: TimeInterval, requireComplete: Bool
    ) async throws -> String {
        let request = try BYORequestBuilder.build(
            config: config,
            systemPrompt: systemPrompt,
            messages: [BYOChatMessage(role: "user", content: userPrompt)],
            maxTokens: maxTokens
        )
        let (data, response) = try await sendWithRetry(request, timeout: timeout)
        guard (200...299).contains(response.statusCode) else {
            throw Self.error(forStatus: response.statusCode)
        }
        // Providers can leave a <think> block in the reply, as the local model does.
        guard let content = BYORequestBuilder.parseContent(provider: config.provider, data: data)
            .map({ MLXQwenCleaner.sanitizeResponse($0) }), !content.isEmpty,
            !(requireComplete && BYORequestBuilder.isCutOff(provider: config.provider, data: data)) else {
            throw BYOClientError.malformedResponse
        }
        return content
    }

    private func sendWithRetry(_ request: URLRequest, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            attempt += 1
            do {
                let result = try await transport.send(request, timeout: timeout)
                let status = result.1.statusCode
                if status == 429 || (500...599).contains(status) {
                    if attempt == 1 {
                        await sleep(Self.retryBackoff)
                        continue
                    }
                    throw Self.error(forStatus: status)
                }
                if (400...499).contains(status) {
                    throw Self.error(forStatus: status)
                }
                return result
            } catch let error as BYOClientError {
                throw error
            } catch let error as URLError where error.code == .timedOut {
                throw BYOClientError.transport("timed out")
            } catch {
                throw BYOClientError.transport(error.localizedDescription)
            }
        }
    }
}


/// Routes every `LLMTextGenerating` call (including map-reduce chunks) through a
/// validated BYO provider and transparently falls back to the local generator.
public final class SummaryRoutingGenerator: LLMTextGenerating, @unchecked Sendable {
    private struct Usage {
        var usedBYO = false
        var usedLocalFallback = false
    }

    private let client: OptionalBYOClient
    private let config: BYOProviderConfig
    private let local: any LLMTextGenerating
    private let usage = OSAllocatedUnfairLock<Usage>(initialState: Usage())

    public init(client: OptionalBYOClient, config: BYOProviderConfig, local: any LLMTextGenerating) {
        self.client = client
        self.config = config
        self.local = local
    }

    public var usedFallback: Bool {
        usage.withLock { $0.usedLocalFallback }
    }

    /// True when at least one chunk was successfully answered by the BYO provider.
    public var usedBYO: Bool {
        usage.withLock { $0.usedBYO }
    }

    public func generate(systemPrompt: String, userPrompt: String, maxTokens: Int) async throws -> String {
        let localGenerator = local
        let outcome = try await client.completeOrFallback(
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            maxTokens: maxTokens,
            config: config,
            timeout: OptionalBYOClient.longRequestTimeout
        ) {
            try await localGenerator.generate(systemPrompt: systemPrompt, userPrompt: userPrompt, maxTokens: maxTokens)
        }
        usage.withLock { usage in
            if outcome.usedFallback {
                usage.usedLocalFallback = true
            } else {
                usage.usedBYO = true
            }
        }
        return outcome.text
    }
}

/// Placeholder local generator used when Qwen3-4B is not installed but a BYO
/// provider is configured; BYO calls still work and produce a clear error if they fail.
public struct UnavailableLocalGenerator: LLMTextGenerating {
    public init() {}

    public func generate(systemPrompt: String, userPrompt: String, maxTokens: Int) async throws -> String {
        throw DictationEngineError.modelsNotInstalled("Qwen3-4B 4-bit")
    }
}
