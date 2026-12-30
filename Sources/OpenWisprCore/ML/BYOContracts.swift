import Foundation

// MARK: - Providers

public enum BYOProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case anthropic
    case openAICompatible = "openai-compatible"
    case ollama

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .anthropic: return "Anthropic"
        case .openAICompatible: return "OpenAI-Compatible"
        case .ollama: return "Ollama"
        }
    }

    public var defaultModelName: String {
        switch self {
        case .anthropic: return "claude-sonnet-4-6"
        case .openAICompatible: return "gpt-4o-mini"
        case .ollama: return "qwen3:4b"
        }
    }

    public var defaultEndpoint: String {
        switch self {
        case .anthropic: return "https://api.anthropic.com/v1"
        case .openAICompatible: return "https://api.openai.com/v1"
        case .ollama: return "http://localhost:11434/v1"
        }
    }

    public var requiresAPIKey: Bool { self != .ollama }

    public var summarySource: SummarySource {
        switch self {
        case .anthropic: return .byoAnthropic
        case .openAICompatible: return .byoOpenAICompatible
        case .ollama: return .byoOllama
        }
    }

    public var privacyLabel: String {
        switch self {
        case .anthropic: return "Anthropic"
        case .openAICompatible: return "OpenAI-Compatible"
        case .ollama: return "Ollama"
        }
    }

    /// `com.openwispr.app.byo.<provider>` Keychain service name (REQ-017).
    public var keychainService: String {
        "com.openwispr.app.byo.\(rawValue)"
    }
}

public enum BYOProviderSelection: String, Codable, CaseIterable, Identifiable, Sendable {
    case local
    case anthropic
    case openAICompatible = "openai-compatible"
    case ollama

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .local: return "On this Mac"
        case .anthropic: return "Anthropic"
        case .openAICompatible: return "OpenAI-compatible"
        case .ollama: return "Ollama"
        }
    }

    public var provider: BYOProvider? {
        switch self {
        case .local: return nil
        case .anthropic: return .anthropic
        case .openAICompatible: return .openAICompatible
        case .ollama: return .ollama
        }
    }

    public var isRemoteCloud: Bool {
        self == .anthropic || self == .openAICompatible
    }

    public init(provider: BYOProvider) {
        switch provider {
        case .anthropic: self = .anthropic
        case .openAICompatible: self = .openAICompatible
        case .ollama: self = .ollama
        }
    }
}

public enum BYOEndpointValidation: Equatable, Sendable {
    case valid(url: URL, isLoopback: Bool)
    case invalid(reason: String)

    public var isValid: Bool {
        if case .valid = self { return true }
        return false
    }
}

/// Strict endpoint policy (REQ-017 / TEST-013):
/// non-loopback endpoints MUST be `https://`; `http://` is allowed ONLY for exact
/// loopback hosts (`localhost`, `127.0.0.1`, `[::1]`), never `localhost.attacker.com`.
public enum BYOEndpointValidator {
    private static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1", "[::1]"]

    public static func isStrictLoopbackHost(_ host: String) -> Bool {
        loopbackHosts.contains(host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public static func validate(_ endpoint: String) -> BYOEndpointValidation {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .invalid(reason: "Enter an endpoint URL (https:// required for remote hosts).")
        }
        if trimmed.unicodeScalars.contains(where: {
            CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
        }) {
            return .invalid(reason: "The endpoint URL cannot contain spaces or control characters.")
        }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              let url = components.url else {
            return .invalid(reason: "Enter a valid URL such as https://api.anthropic.com/v1.")
        }
        if components.user?.isEmpty == false || components.password != nil {
            return .invalid(reason: "Remove credentials from the endpoint URL; API keys go in the Keychain field.")
        }
        let loopback = isStrictLoopbackHost(host)
        switch scheme {
        case "https":
            return .valid(url: url, isLoopback: loopback)
        case "http":
            guard loopback else {
                return .invalid(reason: "Remote endpoints must use https://. http:// is only allowed for localhost, 127.0.0.1, or [::1].")
            }
            return .valid(url: url, isLoopback: true)
        default:
            return .invalid(reason: "Unsupported scheme “\(scheme)”. Use https:// (or http:// for localhost Ollama).")
        }
    }

    public static func validateModelName(_ modelName: String) -> String? {
        let trimmed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Enter a model name (for example claude-sonnet-4-6)." }
        if trimmed.count > 128 { return "Model name must be 128 characters or fewer." }
        if trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return "Model name cannot contain control characters."
        }
        return nil
    }
}

// MARK: - Transport & request building

public protocol BYOTransport: Sendable {
    func send(_ request: URLRequest, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse)
}

/// Delegates that refuse HTTP redirects so provider credentials and transcript
/// bodies can never be forwarded to another host (3xx is returned to the caller
/// and treated as an error/fallback).
final class BYORedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Ephemeral `URLSession` transport: no cookies, no disk cache, no shared credentials,
/// and redirects are blocked.
public final class URLSessionBYOTransport: NSObject, BYOTransport, @unchecked Sendable {
    private let session: URLSession
    private let redirectBlocker: BYORedirectBlocker

    public override init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.waitsForConnectivity = false
        let blocker = BYORedirectBlocker()
        self.redirectBlocker = blocker
        self.session = URLSession(configuration: configuration, delegate: blocker, delegateQueue: nil)
        super.init()
    }

    public func send(_ request: URLRequest, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        var timedRequest = request
        // URLSession's timer restarts with every byte, so it only ends a silent request.
        // The sleep below limits the whole request.
        timedRequest.timeoutInterval = min(timeout, OptionalBYOClient.requestTimeout)
        let (data, response) = try await withThrowingTaskGroup(of: (Data, URLResponse).self) { [session, timedRequest] group in
            group.addTask { try await session.data(for: timedRequest) }
            group.addTask {
                // A cancelled request ends the sleep with CancellationError, not as a timeout.
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
        guard let http = response as? HTTPURLResponse else {
            throw BYOClientError.transport("Non-HTTP response")
        }
        return (data, http)
    }
}

public struct BYOProviderConfig: Equatable, Sendable {
    public let provider: BYOProvider
    public let endpoint: String
    public let modelName: String
    public let apiKey: String

    public init(provider: BYOProvider, endpoint: String, modelName: String, apiKey: String) {
        self.provider = provider
        self.endpoint = endpoint
        self.modelName = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = apiKey
    }
}

public struct BYOChatMessage: Equatable, Sendable {
    public let role: String
    public let content: String

    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}

public enum BYOClientError: Error, Equatable, LocalizedError, Sendable {
    case invalidEndpoint(String)
    case invalidModelName(String)
    case missingAPIKey
    case unauthorized(status: Int)
    case rateLimited(status: Int)
    case server(status: Int)
    case http(status: Int)
    case transport(String)
    case malformedResponse

    public var errorDescription: String? {
        switch self {
        case let .invalidEndpoint(reason): return reason
        case let .invalidModelName(reason): return reason
        case .missingAPIKey: return "Enter an API key before saving."
        case let .unauthorized(status): return "Authentication failed (HTTP \(status)). Check the API key."
        case let .rateLimited(status): return "Rate limited (HTTP \(status)). Try again shortly."
        case let .server(status): return "Provider error (HTTP \(status))."
        case let .http(status): return "Request failed (HTTP \(status))."
        case let .transport(reason): return "Network error: \(reason)"
        case .malformedResponse: return "The provider returned an unexpected response."
        }
    }

    public var fallbackReason: String {
        switch self {
        case .invalidEndpoint: return "invalid endpoint"
        case .invalidModelName: return "invalid model name"
        case .missingAPIKey: return "missing API key"
        case let .unauthorized(status): return "unauthorized (HTTP \(status))"
        case let .rateLimited(status): return "rate limited (HTTP \(status))"
        case let .server(status): return "server error (HTTP \(status))"
        case let .http(status): return "HTTP \(status)"
        case .transport: return "network unavailable"
        case .malformedResponse: return "malformed response"
        }
    }
}

/// Builds Anthropic Messages API / OpenAI-compatible Chat Completions requests.
public enum BYORequestBuilder {
    public static func resolvedURL(for config: BYOProviderConfig) throws -> URL {
        guard case let .valid(baseURL, _) = BYOEndpointValidator.validate(config.endpoint) else {
            throw BYOClientError.invalidEndpoint("Enter a valid endpoint URL.")
        }
        let suffix: String
        switch config.provider {
        case .anthropic: suffix = "messages"
        case .openAICompatible, .ollama: suffix = "chat/completions"
        }
        let basePath = baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if basePath.lowercased().hasSuffix(suffix) {
            return baseURL
        }
        return baseURL.appendingPathComponent(suffix)
    }

    public static func build(
        config: BYOProviderConfig,
        systemPrompt: String?,
        messages: [BYOChatMessage],
        maxTokens: Int,
        stream: Bool = false
    ) throws -> URLRequest {
        guard BYOEndpointValidator.validateModelName(config.modelName) == nil else {
            throw BYOClientError.invalidModelName("Enter a valid model name.")
        }
        if config.provider.requiresAPIKey, config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw BYOClientError.missingAPIKey
        }
        let url = try resolvedURL(for: config)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let body: [String: Any]
        switch config.provider {
        case .anthropic:
            request.setValue(config.apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            var payload: [String: Any] = [
                "model": config.modelName,
                "max_tokens": maxTokens,
                "temperature": 0,
                "messages": messages.map { ["role": $0.role, "content": $0.content] }
            ]
            if let systemPrompt, !systemPrompt.isEmpty {
                payload["system"] = systemPrompt
            }
            if stream { payload["stream"] = true }
            body = payload
        case .openAICompatible, .ollama:
            if !config.apiKey.isEmpty {
                request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
            }
            var openAIMessages: [[String: String]] = []
            if let systemPrompt, !systemPrompt.isEmpty {
                openAIMessages.append(["role": "system", "content": systemPrompt])
            }
            openAIMessages.append(contentsOf: messages.map { ["role": $0.role, "content": $0.content] })
            var payload: [String: Any] = [
                "model": config.modelName,
                "max_tokens": maxTokens,
                "temperature": 0,
                "messages": openAIMessages
            ]
            if stream { payload["stream"] = true }
            body = payload
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// Whether a 2xx body has the provider's shape. It may hold no text: the probe asks for one token.
    public static func isReply(provider: BYOProvider, data: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        switch provider {
        case .anthropic: return json["content"] is [Any]
        case .openAICompatible, .ollama: return (json["choices"] as? [[String: Any]])?.isEmpty == false
        }
    }

    /// Whether the reply stopped at `max_tokens`, so its end is missing.
    public static func isCutOff(provider: BYOProvider, data: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        switch provider {
        case .anthropic: return json["stop_reason"] as? String == "max_tokens"
        case .openAICompatible, .ollama:
            return (json["choices"] as? [[String: Any]])?.first?["finish_reason"] as? String == "length"
        }
    }

    public static func parseContent(provider: BYOProvider, data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        switch provider {
        case .anthropic:
            guard let blocks = json["content"] as? [[String: Any]] else { return nil }
            let texts = blocks.compactMap { block -> String? in
                guard (block["type"] as? String) == "text" else { return nil }
                return block["text"] as? String
            }
            return texts.isEmpty ? nil : texts.joined()
        case .openAICompatible, .ollama:
            guard let choices = json["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String else { return nil }
            return content
        }
    }
}
