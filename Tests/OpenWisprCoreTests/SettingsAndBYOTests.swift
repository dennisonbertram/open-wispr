import AppKit
import Network
import XCTest
import os
@testable import OpenWisprCore

// MARK: - Fakes

final class MockBYOTransport: BYOTransport, @unchecked Sendable {
    enum Kind {
        case http(status: Int, body: String)
        case error(Error)
    }

    struct Call {
        let request: URLRequest
        let timeout: TimeInterval
    }

    private struct State {
        var responses: [Kind]
        var calls: [Call] = []
    }

    private let state: OSAllocatedUnfairLock<State>

    init(responses: [Kind] = []) {
        self.state = OSAllocatedUnfairLock(initialState: State(responses: responses))
    }

    func enqueue(_ kind: Kind) {
        state.withLock { $0.responses.append(kind) }
    }

    var calls: [Call] { state.withLock { $0.calls } }

    func send(_ request: URLRequest, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        let kind: Kind? = state.withLock { s in
            s.calls.append(Call(request: request, timeout: timeout))
            return s.responses.isEmpty ? nil : s.responses.removeFirst()
        }
        guard let kind else { throw URLError(.badServerResponse) }
        switch kind {
        case let .http(status, body):
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )!
            return (Data(body.utf8), response)
        case let .error(error):
            throw error
        }
    }
}

final class SleepRecorder: @unchecked Sendable {
    private let storage = OSAllocatedUnfairLock<[TimeInterval]>(initialState: [])

    var intervals: [TimeInterval] { storage.withLock { $0 } }

    var sleep: @Sendable (TimeInterval) async -> Void {
        { [storage] interval in
            storage.withLock { $0.append(interval) }
        }
    }
}

final class CounterBox: @unchecked Sendable {
    private let storage = OSAllocatedUnfairLock<Int>(initialState: 0)

    var value: Int { storage.withLock { $0 } }

    func increment() { storage.withLock { $0 += 1 } }
}

final class PrivacyRecorder: @unchecked Sendable {
    private let storage = OSAllocatedUnfairLock<[PrivacyStatus]>(initialState: [])

    var statuses: [PrivacyStatus] { storage.withLock { $0 } }
    var last: PrivacyStatus? { statuses.last }
    var record: (PrivacyStatus) -> Void {
        { [storage] status in storage.withLock { $0.append(status) } }
    }
}

actor CountingGenerator: LLMTextGenerating {
    let response: String
    private(set) var calls = 0

    init(response: String) {
        self.response = response
    }

    func generate(systemPrompt: String, userPrompt: String, maxTokens: Int) async throws -> String {
        calls += 1
        return response
    }
}

actor FakeLocalCleaner: DictationCleaning {
    let text: String
    private(set) var calls = 0

    init(text: String = "Local cleaned text") {
        self.text = text
    }

    func clean(rawText: String, dictionary: [DictionaryEntry]) async throws -> String {
        calls += 1
        return text
    }
}

func sampleAnthropicBody(_ text: String = "pong") -> String {
    let payload: [String: Any] = ["content": [["type": "text", "text": text]]]
    let data = try! JSONSerialization.data(withJSONObject: payload)
    return String(data: data, encoding: .utf8)!
}

func sampleOpenAIBody(_ text: String = "pong") -> String {
    let payload: [String: Any] = ["choices": [["message": ["role": "assistant", "content": text]]]]
    let data = try! JSONSerialization.data(withJSONObject: payload)
    return String(data: data, encoding: .utf8)!
}

// MARK: - Endpoint, validation, Keychain, privacy

final class SettingsAndBYOTests: XCTestCase {
    private var tempDirectories: [URL] = []
    private var defaultsSuites: [String] = []

    override func tearDown() {
        super.tearDown()
        for url in tempDirectories { try? FileManager.default.removeItem(at: url) }
        tempDirectories.removeAll()
        for suite in defaultsSuites { UserDefaults().removePersistentDomain(forName: suite) }
        defaultsSuites.removeAll()
    }

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("openwispr-settings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        tempDirectories.append(url)
        return url
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "openwispr-settings-tests-\(UUID().uuidString)"
        defaultsSuites.append(suite)
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    // MARK: - Strict endpoint validation (TEST-013)

    func testEndpointValidatorRejectsLocalhostAttackerAndAllowsStrictHTTPSOrLoopback() {
        // Rejections: http is only for exact loopback hosts.
        let rejected = [
            "http://localhost.attacker.com/v1",
            "http://localhost.attacker.com",
            "http://127.0.0.1.attacker.com/v1",
            "http://localhost.evil.com",
            "http://[::1].attacker.com/v1",
            "http://192.168.1.10:11434/v1",
            "http://api.anthropic.com/v1",
            "ftp://api.anthropic.com/v1",
            "api.anthropic.com/v1",
            "https://",
            "",
            "   ",
            "https://user:pass@api.anthropic.com/v1",
            "https://api.anthropic.com/v1 with spaces"
        ]
        for endpoint in rejected {
            let result = BYOEndpointValidator.validate(endpoint)
            XCTAssertFalse(result.isValid, "Expected rejection for: \(endpoint)")
        }
        // HTTPS from any host (even one containing "localhost.attacker.com") is allowed.
        guard case let .valid(url, isLoopback) = BYOEndpointValidator.validate("https://api.anthropic.com/v1") else {
            return XCTFail("https remote endpoint must be valid")
        }
        XCTAssertEqual(url.absoluteString, "https://api.anthropic.com/v1")
        XCTAssertFalse(isLoopback)
        XCTAssertTrue(BYOEndpointValidator.validate("https://localhost.attacker.com/v1").isValid)
        XCTAssertTrue(BYOEndpointValidator.validate("https://api.openai.com/v1/chat/completions").isValid)

        // Loopback http endpoints are allowed with boundary checks.
        for loopback in ["http://localhost:11434/v1", "http://127.0.0.1:11434/v1", "http://[::1]:11434/v1"] {
            guard case let .valid(_, flag) = BYOEndpointValidator.validate(loopback) else {
                return XCTFail("Expected loopback URL to be valid: \(loopback)")
            }
            XCTAssertTrue(flag, "\(loopback) must be flagged loopback")
        }
        XCTAssertTrue(BYOEndpointValidator.isStrictLoopbackHost("localhost"))
        XCTAssertTrue(BYOEndpointValidator.isStrictLoopbackHost("LOCALHOST"))
        XCTAssertTrue(BYOEndpointValidator.isStrictLoopbackHost("127.0.0.1"))
        XCTAssertFalse(BYOEndpointValidator.isStrictLoopbackHost("localhost.attacker.com"))
        XCTAssertFalse(BYOEndpointValidator.isStrictLoopbackHost("127.0.0.1.attacker.com"))

        // Model name validation.
        XCTAssertNil(BYOEndpointValidator.validateModelName("claude-sonnet-4-6"))
        XCTAssertNotNil(BYOEndpointValidator.validateModelName("  "))
        XCTAssertNotNil(BYOEndpointValidator.validateModelName(String(repeating: "a", count: 129)))
        XCTAssertNotNil(BYOEndpointValidator.validateModelName("bad\nname"))

        // Resolved provider paths.
        let anthropic = BYOProviderConfig(provider: .anthropic, endpoint: "https://api.anthropic.com/v1", modelName: "claude-sonnet-4-6", apiKey: "k")
        XCTAssertEqual(try BYORequestBuilder.resolvedURL(for: anthropic).absoluteString, "https://api.anthropic.com/v1/messages")
        let anthropicFull = BYOProviderConfig(provider: .anthropic, endpoint: "https://api.anthropic.com/v1/messages", modelName: "claude-sonnet-4-6", apiKey: "k")
        XCTAssertEqual(try BYORequestBuilder.resolvedURL(for: anthropicFull).absoluteString, "https://api.anthropic.com/v1/messages")
        let openAI = BYOProviderConfig(provider: .openAICompatible, endpoint: "https://api.openai.com/v1", modelName: "gpt-4o-mini", apiKey: "k")
        XCTAssertEqual(try BYORequestBuilder.resolvedURL(for: openAI).absoluteString, "https://api.openai.com/v1/chat/completions")
        let ollama = BYOProviderConfig(provider: .ollama, endpoint: "http://localhost:11434/v1", modelName: "qwen3:4b", apiKey: "")
        XCTAssertEqual(try BYORequestBuilder.resolvedURL(for: ollama).absoluteString, "http://localhost:11434/v1/chat/completions")
        let invalidConfig = BYOProviderConfig(provider: .anthropic, endpoint: "http://localhost.attacker.com/v1", modelName: "claude-sonnet-4-6", apiKey: "k")
        XCTAssertThrowsError(try BYORequestBuilder.resolvedURL(for: invalidConfig))
    }

    func testValidateAndSaveRejectsEmptyKeyAndInvalidURLWithoutProbeOrKeychainWrite() async throws {
        let keychain = InMemoryKeychainStore()
        let transport = MockBYOTransport()
        let client = OptionalBYOClient(transport: transport, keychain: keychain, sleep: { _ in })

        // http://localhost.attacker.com must be rejected locally — no network call, no Keychain write.
        let badURL = await client.validateAndSave(
            provider: .anthropic,
            endpoint: "http://localhost.attacker.com/v1",
            modelName: "claude-sonnet-4-6",
            apiKey: "sk-ant-valid"
        )
        XCTAssertFalse(badURL.isSuccess)
        XCTAssertTrue(badURL.message.contains("https://"))
        XCTAssertTrue(transport.calls.isEmpty, "Invalid URL must never trigger a network probe")
        XCTAssertTrue(keychain.isEmpty)

        // Empty API key rejected before any probe.
        let emptyKey = await client.validateAndSave(
            provider: .anthropic,
            endpoint: "https://api.anthropic.com/v1",
            modelName: "claude-sonnet-4-6",
            apiKey: "   "
        )
        XCTAssertFalse(emptyKey.isSuccess)
        XCTAssertTrue(emptyKey.message.isEmpty == false)
        XCTAssertTrue(transport.calls.isEmpty)
        XCTAssertTrue(keychain.isEmpty)
        XCTAssertNil(client.loadAPIKey(for: .anthropic))

        // Empty model name rejected before any probe.
        let emptyModel = await client.validateAndSave(
            provider: .openAICompatible,
            endpoint: "https://api.openai.com/v1",
            modelName: "  ",
            apiKey: "sk-openai"
        )
        XCTAssertFalse(emptyModel.isSuccess)
        XCTAssertTrue(transport.calls.isEmpty)
        XCTAssertTrue(keychain.isEmpty)

        // Ollama requires a loopback endpoint.
        let nonLoopbackOllama = await client.validateAndSave(
            provider: .ollama,
            endpoint: "https://ollama.example.com/v1",
            modelName: "qwen3:4b",
            apiKey: ""
        )
        XCTAssertFalse(nonLoopbackOllama.isSuccess)
        XCTAssertTrue(transport.calls.isEmpty)
    }

    func testProbeSuccessPersistsToKeychainAndFailureDoesNot() async throws {
        let keychain = InMemoryKeychainStore()
        let transport = MockBYOTransport()
        let client = OptionalBYOClient(transport: transport, keychain: keychain, sleep: { _ in })

        XCTAssertEqual(OptionalBYOClient.keychainService(for: .anthropic), "com.openwispr.app.byo.anthropic")
        XCTAssertEqual(OptionalBYOClient.keychainService(for: .openAICompatible), "com.openwispr.app.byo.openai-compatible")
        XCTAssertEqual(OptionalBYOClient.keychainService(for: .ollama), "com.openwispr.app.byo.ollama")

        // A 401 probe fails and never saves the key.
        transport.enqueue(.http(status: 401, body: "{\"error\":\"bad key\"}"))
        let failed = await client.validateAndSave(
            provider: .anthropic,
            endpoint: "https://api.anthropic.com/v1",
            modelName: "claude-sonnet-4-6",
            apiKey: "sk-ant-bad"
        )
        XCTAssertFalse(failed.isSuccess)
        XCTAssertTrue(failed.message.contains("401"))
        XCTAssertTrue(keychain.isEmpty)
        XCTAssertNil(client.loadAPIKey(for: .anthropic))

        // Successful Anthropic probe: verify request shape then Keychain persistence.
        transport.enqueue(.http(status: 200, body: sampleAnthropicBody()))
        let ok = await client.validateAndSave(
            provider: .anthropic,
            endpoint: "https://api.anthropic.com/v1",
            modelName: "claude-sonnet-4-6",
            apiKey: "  sk-ant-valid  "
        )
        XCTAssertTrue(ok.isSuccess)
        XCTAssertTrue(ok.message.contains("Keychain"))
        XCTAssertEqual(client.loadAPIKey(for: .anthropic), "sk-ant-valid")
        XCTAssertEqual(keychain.storedKeys, ["com.openwispr.app.byo.anthropic|apiKey"])
        let probeCall = try XCTUnwrap(transport.calls.last)
        XCTAssertEqual(probeCall.request.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(probeCall.request.httpMethod, "POST")
        XCTAssertEqual(probeCall.timeout, OptionalBYOClient.probeTimeout)
        XCTAssertEqual(probeCall.request.value(forHTTPHeaderField: "x-api-key"), "sk-ant-valid")
        XCTAssertEqual(probeCall.request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        let probeBody = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(probeCall.request.httpBody)) as? [String: Any])
        XCTAssertEqual(probeBody["max_tokens"] as? Int, 1, "Probe must request exactly 1 token")
        XCTAssertEqual(probeBody["model"] as? String, "claude-sonnet-4-6")
        let probeMessages = try XCTUnwrap(probeBody["messages"] as? [[String: Any]])
        XCTAssertEqual(probeMessages.first?["content"] as? String, "ping")

        // Successful OpenAI-compatible probe.
        transport.enqueue(.http(status: 200, body: sampleOpenAIBody()))
        let openAI = await client.validateAndSave(
            provider: .openAICompatible,
            endpoint: "https://api.openai.com/v1",
            modelName: "gpt-4o-mini",
            apiKey: "sk-openai-valid"
        )
        XCTAssertTrue(openAI.isSuccess)
        XCTAssertEqual(client.loadAPIKey(for: .openAICompatible), "sk-openai-valid")
        let openAICall = try XCTUnwrap(transport.calls.last)
        XCTAssertEqual(openAICall.request.url?.absoluteString, "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(openAICall.request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-openai-valid")

        // Successful local Ollama probe (empty key allowed, no Authorization header).
        transport.enqueue(.http(status: 200, body: sampleOpenAIBody()))
        let ollama = await client.validateAndSave(
            provider: .ollama,
            endpoint: "http://localhost:11434/v1",
            modelName: "qwen3:4b",
            apiKey: ""
        )
        XCTAssertTrue(ollama.isSuccess)
        let ollamaCall = try XCTUnwrap(transport.calls.last)
        XCTAssertEqual(ollamaCall.request.url?.absoluteString, "http://localhost:11434/v1/chat/completions")
        XCTAssertNil(ollamaCall.request.value(forHTTPHeaderField: "Authorization"))
    }

    func testSystemKeychainRoundTrip() throws {
        let store = SystemKeychainStore()
        let service = "com.openwispr.keychain-test.\(UUID().uuidString)"
        defer { _ = try? store.deleteAll(service: service) }

        XCTAssertNil(store.load(service: service, account: "apiKey"))
        try store.save(data: Data("secret-one".utf8), service: service, account: "apiKey")
        XCTAssertEqual(store.load(service: service, account: "apiKey"), Data("secret-one".utf8))

        // Updating overwrites in place.
        try store.save(data: Data("secret-two".utf8), service: service, account: "apiKey")
        XCTAssertEqual(store.load(service: service, account: "apiKey"), Data("secret-two".utf8))

        try store.delete(service: service, account: "apiKey")
        XCTAssertNil(store.load(service: service, account: "apiKey"))

        // deleteAll removes all accounts under a service and reports the removal.
        try store.save(data: Data("a".utf8), service: service, account: "apiKey")
        XCTAssertEqual(try store.deleteAll(service: service), 1)
        XCTAssertNil(store.load(service: service, account: "apiKey"))
        XCTAssertEqual(try store.deleteAll(service: service), 0)
    }

    @MainActor
    func testHonestPrivacyPillStaysLocalUntilSuccessfulValidation() async throws {
        let defaults = makeDefaults()
        let keychain = InMemoryKeychainStore()
        let settingsStore = BYOSettingsStore(defaults: defaults)
        let transport = MockBYOTransport()
        let client = OptionalBYOClient(transport: transport, keychain: keychain, sleep: { _ in })
        let privacyRecorder = PrivacyRecorder()
        let dataRoot = try makeTempDirectory()
        let launchAtLogin = FakeLaunchAtLogin(isEnabled: false)

        let viewModel = SettingsViewModel(
            database: nil,
            keychain: keychain,
            settingsStore: settingsStore,
            defaults: defaults,
            dataRoot: dataRoot,
            client: client,
            launchAtLogin: launchAtLogin,
            onHotkeysChanged: { _ in },
            onPreferencesChanged: { privacyRecorder.record(settingsStore.privacyStatus(keychain: keychain)) },
            onWipeCompleted: { _ in }
        )

        let initial = viewModel.privacyStatus
        XCTAssertEqual(initial, .localOnly)
        XCTAssertEqual(initial.pillText, "Runs on this Mac")
        XCTAssertTrue(initial.isLocalOnly)

        // Selecting BYO Anthropic before validation must NOT switch the badges.
        viewModel.setSummaryProviderSelection(.anthropic)
        viewModel.selectEditingProvider(.anthropic)
        viewModel.updateBYOEndpoint("http://localhost.attacker.com/v1")
        viewModel.updateBYOModelName("claude-sonnet-4-6")
        viewModel.updateBYOAPIKey("sk-ant-123")
        let rejected = await viewModel.validateAndSaveBYO()
        XCTAssertFalse(rejected.isSuccess)
        XCTAssertEqual(viewModel.privacyStatus, .localOnly, "Invalid URL must keep badges 100% Local")
        XCTAssertTrue(keychain.isEmpty)
        XCTAssertTrue(transport.calls.isEmpty)
        XCTAssertFalse(settingsStore.isProviderActive(.anthropic, keychain: keychain))

        // Empty API key also keeps badges local.
        viewModel.updateBYOEndpoint("https://api.anthropic.com/v1")
        viewModel.updateBYOAPIKey("")
        let emptyKey = await viewModel.validateAndSaveBYO()
        XCTAssertFalse(emptyKey.isSuccess)
        XCTAssertEqual(viewModel.privacyStatus, .localOnly)
        XCTAssertTrue(keychain.isEmpty)
        XCTAssertTrue(transport.calls.isEmpty)

        // Successful validation saves the key and switches every badge consistently.
        transport.enqueue(.http(status: 200, body: sampleAnthropicBody()))
        viewModel.updateBYOAPIKey("sk-ant-good")
        let success = await viewModel.validateAndSaveBYO()
        XCTAssertTrue(success.isSuccess)
        let active = viewModel.privacyStatus
        XCTAssertEqual(active, .byo(summaryProvider: "Anthropic", dictationProvider: nil))
        XCTAssertFalse(active.isLocalOnly)
        XCTAssertEqual(active.pillText, "Summaries: Anthropic")
        XCTAssertEqual(privacyRecorder.last, active, "All surfaces receive the same honest privacy state")
        XCTAssertEqual(keychain.load(service: "com.openwispr.app.byo.anthropic", account: "apiKey"), Data("sk-ant-good".utf8))
        XCTAssertTrue(settingsStore.isProviderActive(.anthropic, keychain: keychain))

        // Editing the endpoint invalidates validation until re-probed (badges return to local).
        viewModel.updateBYOEndpoint("https://api.openai.com/v1")
        XCTAssertEqual(viewModel.privacyStatus, .localOnly)
        XCTAssertFalse(settingsStore.isProviderActive(.anthropic, keychain: keychain))

        // Switching back to local restores the local-only badge.
        transport.enqueue(.http(status: 200, body: sampleAnthropicBody()))
        viewModel.updateBYOEndpoint("https://api.anthropic.com/v1")
        _ = await viewModel.validateAndSaveBYO()
        viewModel.setSummaryProviderSelection(.local)
        XCTAssertEqual(viewModel.privacyStatus, .localOnly)
    }

    // MARK: - BYO fallback & retry policy (REQ-012, REQ-017)

    func testBYOFallbackToLocalOn401And429RetryPolicy() async throws {
        let keychain = InMemoryKeychainStore()
        let config = BYOProviderConfig(provider: .anthropic, endpoint: "https://api.anthropic.com/v1", modelName: "claude-sonnet-4-6", apiKey: "sk-ant-test")

        // 401: zero retries, zero sleeps, immediate local fallback.
        do {
            let transport = MockBYOTransport(responses: [.http(status: 401, body: "{}")])
            let sleeper = SleepRecorder()
            let client = OptionalBYOClient(transport: transport, keychain: keychain, sleep: sleeper.sleep)
            let localCalls = CounterBox()
            let outcome = try await client.completeOrFallback(
                systemPrompt: "sys",
                userPrompt: "hello",
                maxTokens: 64,
                config: config,
                localFallback: { localCalls.increment(); return "LOCAL RESULT" }
            )
            XCTAssertTrue(outcome.usedFallback)
            XCTAssertEqual(outcome.text, "LOCAL RESULT")
            XCTAssertEqual(outcome.fallbackReason, "unauthorized (HTTP 401)")
            XCTAssertEqual(transport.calls.count, 1, "401 must not be retried")
            XCTAssertTrue(sleeper.intervals.isEmpty)
            XCTAssertEqual(localCalls.value, 1)
            XCTAssertEqual(transport.calls.first?.timeout, OptionalBYOClient.requestTimeout)
            XCTAssertEqual(transport.calls.first?.timeout, 20)
        }

        // 403: zero retries, immediate fallback.
        do {
            let transport = MockBYOTransport(responses: [.http(status: 403, body: "{}")])
            let sleeper = SleepRecorder()
            let client = OptionalBYOClient(transport: transport, keychain: keychain, sleep: sleeper.sleep)
            let outcome = try await client.completeOrFallback(systemPrompt: nil, userPrompt: "hi", maxTokens: 32, config: config) { "LOCAL" }
            XCTAssertTrue(outcome.usedFallback)
            XCTAssertEqual(outcome.fallbackReason, "unauthorized (HTTP 403)")
            XCTAssertEqual(transport.calls.count, 1)
            XCTAssertTrue(sleeper.intervals.isEmpty)
        }

        // 429 twice: exactly one backoff retry (1 s), then fallback.
        do {
            let transport = MockBYOTransport(responses: [.http(status: 429, body: "{}"), .http(status: 429, body: "{}")])
            let sleeper = SleepRecorder()
            let client = OptionalBYOClient(transport: transport, keychain: keychain, sleep: sleeper.sleep)
            let outcome = try await client.completeOrFallback(systemPrompt: nil, userPrompt: "hi", maxTokens: 32, config: config) { "LOCAL AFTER 429" }
            XCTAssertTrue(outcome.usedFallback)
            XCTAssertEqual(outcome.text, "LOCAL AFTER 429")
            XCTAssertEqual(outcome.fallbackReason, "rate limited (HTTP 429)")
            XCTAssertEqual(transport.calls.count, 2)
            XCTAssertEqual(sleeper.intervals, [OptionalBYOClient.retryBackoff])
            XCTAssertEqual(OptionalBYOClient.retryBackoff, 1.0)
        }

        // 500 then 200: one retry succeeds, no fallback.
        do {
            let transport = MockBYOTransport(responses: [
                .http(status: 500, body: "{}"),
                .http(status: 200, body: sampleAnthropicBody("BYO CLEANED"))
            ])
            let sleeper = SleepRecorder()
            let client = OptionalBYOClient(transport: transport, keychain: keychain, sleep: sleeper.sleep)
            let localCalls = CounterBox()
            let outcome = try await client.completeOrFallback(systemPrompt: "sys", userPrompt: "hi", maxTokens: 32, config: config) { localCalls.increment(); return "LOCAL" }
            XCTAssertFalse(outcome.usedFallback)
            XCTAssertNil(outcome.fallbackReason)
            XCTAssertEqual(outcome.text, "BYO CLEANED")
            XCTAssertEqual(outcome.providerLabel, "Anthropic")
            XCTAssertEqual(transport.calls.count, 2)
            XCTAssertEqual(sleeper.intervals, [1.0])
            XCTAssertEqual(localCalls.value, 0)
        }

        // 429 then 200: retry succeeds without fallback.
        do {
            let transport = MockBYOTransport(responses: [
                .http(status: 429, body: "{}"),
                .http(status: 200, body: sampleAnthropicBody("OK AFTER RETRY"))
            ])
            let sleeper = SleepRecorder()
            let client = OptionalBYOClient(transport: transport, keychain: keychain, sleep: sleeper.sleep)
            let outcome = try await client.completeOrFallback(systemPrompt: nil, userPrompt: "hi", maxTokens: 32, config: config) { "LOCAL" }
            XCTAssertFalse(outcome.usedFallback)
            XCTAssertEqual(outcome.text, "OK AFTER RETRY")
            XCTAssertEqual(transport.calls.count, 2)
            XCTAssertEqual(sleeper.intervals, [1.0])
        }

        // Network error/timeout: immediate local fallback, no retry.
        do {
            let transport = MockBYOTransport(responses: [.error(URLError(.timedOut))])
            let sleeper = SleepRecorder()
            let client = OptionalBYOClient(transport: transport, keychain: keychain, sleep: sleeper.sleep)
            let outcome = try await client.completeOrFallback(systemPrompt: nil, userPrompt: "hi", maxTokens: 32, config: config) { "LOCAL OFFLINE" }
            XCTAssertTrue(outcome.usedFallback)
            XCTAssertEqual(outcome.text, "LOCAL OFFLINE")
            XCTAssertEqual(outcome.fallbackReason, "network unavailable")
            XCTAssertEqual(transport.calls.count, 1)
            XCTAssertTrue(sleeper.intervals.isEmpty)
        }

        // Malformed 200 body falls back too.
        do {
            let transport = MockBYOTransport(responses: [.http(status: 200, body: "{\"unexpected\":true}")])
            let client = OptionalBYOClient(transport: transport, keychain: keychain, sleep: { _ in })
            let outcome = try await client.completeOrFallback(systemPrompt: nil, userPrompt: "hi", maxTokens: 32, config: config) { "LOCAL MALFORMED" }
            XCTAssertTrue(outcome.usedFallback)
            XCTAssertEqual(outcome.fallbackReason, "malformed response")
            XCTAssertEqual(outcome.text, "LOCAL MALFORMED")
        }
    }

    func testSummaryRoutingGeneratorUsesBYOForEveryCallAndFallsBackLocally() async throws {
        let keychain = InMemoryKeychainStore()
        let config = BYOProviderConfig(provider: .anthropic, endpoint: "https://api.anthropic.com/v1", modelName: "claude-sonnet-4-6", apiKey: "sk-ant-test")
        let meeting = Meeting(id: "m-1", title: "Call", platform: .zoom, startedAt: 0, endedAt: 60_000, status: .completed)
        let turns = [Turn(id: "t1", meetingID: "m-1", channel: .you, speakerName: "You", startMs: 5_000, endMs: 9_000, text: "I'll ring the printer tomorrow.")]
        let notes = "SUBJECTS | Printer\nTASK | 00:05 | You | Ring the printer tomorrow"
        let expected = MeetingSummary(topics: ["Printer"], decisions: [], actions: ["You: Ring the printer tomorrow"])

        let transport = MockBYOTransport(responses: [
            .http(status: 200, body: sampleAnthropicBody(notes)), .http(status: 200, body: sampleAnthropicBody("1 | KEEP"))
        ])
        let client = OptionalBYOClient(transport: transport, keychain: keychain, sleep: SleepRecorder().sleep)
        let local = CountingGenerator(response: "SUBJECTS | LOCAL")
        let routing = SummaryRoutingGenerator(client: client, config: config, local: local)
        let result = try await MeetingSummarizer(generator: routing).summarize(meeting: meeting, turns: turns)
        XCTAssertEqual(result.summary, expected)
        XCTAssertEqual(transport.calls.count, 2, "The notes and their check both go to the provider")
        XCTAssertFalse(routing.usedFallback)
        let localCalls = await local.calls
        XCTAssertEqual(localCalls, 0)
        XCTAssertTrue(transport.calls.allSatisfy { $0.request.url?.absoluteString == "https://api.anthropic.com/v1/messages" })

        // A provider that refuses every call: this Mac answers each one instead.
        let failingTransport = MockBYOTransport(responses: Array(repeating: .http(status: 401, body: "{}"), count: 4))
        let failingClient = OptionalBYOClient(transport: failingTransport, keychain: keychain, sleep: { _ in })
        let localFallback = CountingGenerator(response: notes)
        let failingRouting = SummaryRoutingGenerator(client: failingClient, config: config, local: localFallback)
        let fallbackResult = try await MeetingSummarizer(generator: failingRouting).summarize(meeting: meeting, turns: turns)
        XCTAssertTrue(failingRouting.usedFallback)
        XCTAssertEqual(failingTransport.calls.count, 2, "401 is not retried")
        let fallbackLocalCalls = await localFallback.calls
        XCTAssertEqual(fallbackLocalCalls, 2)
        XCTAssertEqual(fallbackResult.summary, expected)
    }

    func testBYODictationCleanerRoutesAndFallsBackToLocal() async throws {
        let keychain = InMemoryKeychainStore()
        let defaults = makeDefaults()
        let settings = BYOSettingsStore(defaults: defaults)
        let transport = MockBYOTransport()
        let sleeper = SleepRecorder()
        let client = OptionalBYOClient(transport: transport, keychain: keychain, sleep: sleeper.sleep)
        let local = FakeLocalCleaner(text: "Local fallback text")

        // Not active -> routes straight to local Qwen3-4B with zero network calls.
        let cleanerInactive = BYODictationCleaner(client: client, settings: settings, keychain: keychain, localFallback: local)
        let inactiveResult = try await cleanerInactive.clean(rawText: "um hello", dictionary: [])
        XCTAssertEqual(inactiveResult, "Local fallback text")
        let inactiveLocalCalls = await local.calls
        XCTAssertEqual(inactiveLocalCalls, 1)
        XCTAssertTrue(transport.calls.isEmpty)

        // Activate BYO for dictation: validated fingerprint + keychain key.
        try keychain.save(data: Data("sk-ant-key".utf8), service: BYOProvider.anthropic.keychainService, account: OptionalBYOClient.keychainAccount)
        settings.setEndpoint(BYOProvider.anthropic.defaultEndpoint, for: .anthropic)
        settings.setModelName(BYOProvider.anthropic.defaultModelName, for: .anthropic)
        settings.setValidated(provider: .anthropic, endpoint: BYOProvider.anthropic.defaultEndpoint, modelName: BYOProvider.anthropic.defaultModelName)
        settings.dictationSelection = .anthropic
        XCTAssertEqual(settings.privacyStatus(keychain: keychain), .byo(summaryProvider: nil, dictationProvider: "Anthropic"))

        let cleaner = BYODictationCleaner(client: client, settings: settings, keychain: keychain, localFallback: local)
        let dictionary = [DictionaryEntry(misspelling: "whisper flow", replacement: "Wispr Flow", updatedAt: 1)]

        // BYO success returns provider text, local not called.
        transport.enqueue(.http(status: 200, body: sampleAnthropicBody("BYO cleaned text")))
        let byoResult = try await cleaner.clean(rawText: "um ship whisper flow", dictionary: dictionary)
        XCTAssertEqual(byoResult, "BYO cleaned text")
        let callsAfterSuccess = await local.calls
        XCTAssertEqual(callsAfterSuccess, 1)
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(transport.calls.last?.request.httpBody)) as? [String: Any])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let prompt = try XCTUnwrap(messages.first?["content"] as? String)
        XCTAssertTrue(prompt.contains("<dictionary>"))
        XCTAssertTrue(prompt.contains("whisper flow -> Wispr Flow"))
        XCTAssertTrue(prompt.contains("<dictation>"))
        XCTAssertTrue(prompt.contains("/no_think"))
        XCTAssertGreaterThanOrEqual(body["max_tokens"] as? Int ?? 0, 32)
        XCTAssertEqual(body["temperature"] as? Int, 0)

        // BYO 401 -> automatic local Qwen3-4B fallback.
        transport.enqueue(.http(status: 401, body: "{}"))
        let fallbackResult = try await cleaner.clean(rawText: "um second take", dictionary: dictionary)
        XCTAssertEqual(fallbackResult, "Local fallback text")
        let callsAfterFallback = await local.calls
        XCTAssertEqual(callsAfterFallback, 2)

        // Without any local fallback installed, BYO success still works.
        let cleanerNoLocal = BYODictationCleaner(client: client, settings: settings, keychain: keychain, localFallback: nil)
        transport.enqueue(.http(status: 200, body: sampleAnthropicBody("BYO only")))
        let byoOnly = try await cleanerNoLocal.clean(rawText: "hello", dictionary: [])
        XCTAssertEqual(byoOnly, "BYO only")
    }

    // MARK: - Settings preferences & hotkeys (REQ-016)

    @MainActor
    func testSettingsViewModelPreferencesHotkeysAndVoiceprints() async throws {
        let root = try makeTempDirectory()
        let db = try DatabaseManager(url: root.appendingPathComponent("openwispr.sqlite"))
        let defaults = makeDefaults()
        let keychain = InMemoryKeychainStore()
        let launchAtLogin = FakeLaunchAtLogin(isEnabled: false)
        try db.saveVoiceprint(Voiceprint(id: "vp-1", displayName: "Priya Patel", embedding: Voiceprint.encode(vector: [1, 0]), sampleCount: 1, createdAt: 1, updatedAt: 1))

        var appliedConfigs: [HotkeyConfiguration] = []
        var preferencesChanged = 0
        let viewModel = SettingsViewModel(
            database: db,
            keychain: keychain,
            settingsStore: BYOSettingsStore(defaults: defaults),
            defaults: defaults,
            dataRoot: root,
            launchAtLogin: launchAtLogin,
            onHotkeysChanged: { appliedConfigs.append($0) },
            onPreferencesChanged: { preferencesChanged += 1 }
        )

        // Defaults.
        XCTAssertEqual(viewModel.activationMode, .hold)
        XCTAssertEqual(viewModel.primaryKey, .fn)
        XCTAssertNil(viewModel.secondaryKey)
        XCTAssertEqual(viewModel.pasteRestoreDelayMs, 400)
        XCTAssertFalse(viewModel.instantAutoStart)
        XCTAssertFalse(viewModel.rawASROnly)
        XCTAssertEqual(viewModel.audioRetention, .fourteenDays)
        XCTAssertEqual(viewModel.privacyStatus, .localOnly)
        XCTAssertEqual(viewModel.savedVoiceprints.map(\.displayName), ["Priya Patel"])
        XCTAssertFalse(viewModel.isAltGrWarningVisible)

        // Paste-restore delay clamps to 150...800 ms and persists + applies live.
        viewModel.setPasteRestoreDelay(50)
        XCTAssertEqual(viewModel.pasteRestoreDelayMs, 150)
        XCTAssertEqual(defaults.integer(forKey: AppPreferenceKeys.pasteRestoreDelayMs), 150)
        XCTAssertEqual(appliedConfigs.last?.pasteRestoreDelayMs, 150)
        viewModel.setPasteRestoreDelay(1000)
        XCTAssertEqual(viewModel.pasteRestoreDelayMs, 800)
        viewModel.setPasteRestoreDelay(300)
        XCTAssertEqual(viewModel.pasteRestoreDelayMs, 300)
        XCTAssertEqual(appliedConfigs.last?.pasteRestoreDelayMs, 300)

        // Activation mode + dual PTT keys + ISO AltGr warning.
        viewModel.setActivationMode(.toggle)
        XCTAssertEqual(defaults.string(forKey: AppPreferenceKeys.activationMode), ActivationMode.toggle.rawValue)
        XCTAssertEqual(appliedConfigs.last?.activationMode, .toggle)
        viewModel.setSecondaryKey(.f13)
        XCTAssertEqual(viewModel.secondaryKey, .f13)
        viewModel.setPrimaryKey(.f13)
        XCTAssertEqual(viewModel.primaryKey, .f13)
        XCTAssertNil(viewModel.secondaryKey, "Setting primary to the existing secondary clears the duplicate")
        viewModel.setSecondaryKey(.rightOption)
        XCTAssertTrue(viewModel.isAltGrWarningVisible)
        XCTAssertEqual(appliedConfigs.last?.primaryKey, .f13)
        XCTAssertEqual(appliedConfigs.last?.secondaryKey, .rightOption)
        XCTAssertEqual(defaults.string(forKey: AppPreferenceKeys.primaryPTTKey), PTTKey.f13.rawValue)
        XCTAssertEqual(defaults.string(forKey: AppPreferenceKeys.secondaryPTTKey), PTTKey.rightOption.rawValue)
        viewModel.setSecondaryKey(.f13) // equals primary -> None
        XCTAssertNil(viewModel.secondaryKey)
        XCTAssertNil(defaults.string(forKey: AppPreferenceKeys.secondaryPTTKey))
        XCTAssertFalse(viewModel.isAltGrWarningVisible)

        // Toggles + retention + Obsidian folder persist.
        viewModel.setInstantAutoStart(true)
        XCTAssertTrue(defaults.bool(forKey: AppPreferenceKeys.instantAutoStart))
        viewModel.setRawASROnly(true)
        XCTAssertTrue(defaults.bool(forKey: AppPreferenceKeys.rawASROnly))
        viewModel.setPreferBuiltInMic(true)
        XCTAssertTrue(defaults.bool(forKey: AppPreferenceKeys.preferBuiltInMic))
        viewModel.setAudioRetention(.immediate)
        XCTAssertEqual(AudioRetentionPolicy.current(defaults: defaults), .immediate)
        viewModel.setObsidianFolder("/tmp/Obsidian Vault")
        XCTAssertEqual(defaults.string(forKey: AppPreferenceKeys.obsidianFolder), "/tmp/Obsidian Vault")
        viewModel.clearObsidianFolder()
        XCTAssertNil(defaults.string(forKey: AppPreferenceKeys.obsidianFolder))
        XCTAssertGreaterThan(preferencesChanged, 5)

        // Saved voiceprint forget removes it from SQLite and the UI list.
        viewModel.forgetVoiceprint(id: "vp-1")
        XCTAssertTrue(viewModel.savedVoiceprints.isEmpty)
        XCTAssertTrue(try db.voiceprints().isEmpty)
    }

    // MARK: - Confirmed deletion & full uninstall wipe (TEST-015)

    func testConfirmedMeetingDeletionRemovesSQLiteTurnsFTSAndAudioDirectory() throws {
        let root = try makeTempDirectory()
        let db = try DatabaseManager(url: root.appendingPathComponent("openwispr.sqlite"))
        let audioRoot = root.appendingPathComponent("audio", isDirectory: true)
        for id in ["m-delete", "m-keep"] {
            let dir = audioRoot.appendingPathComponent(id, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(repeating: 0x11, count: 64).write(to: dir.appendingPathComponent("remote-00001.caf"))
            _ = try db.insertMeeting(Meeting(id: id, title: "Meeting \(id)", platform: .zoom, startedAt: id == "m-delete" ? 200 : 100, endedAt: 300, status: .completed, audioDir: dir.path))
            try db.insertTurn(Turn(id: "t-\(id)", meetingID: id, channel: .remote, speakerName: "Priya Patel", startMs: 0, endMs: 100, text: "UniqueTerm\(id) discussion"))
        }
        XCTAssertEqual(try db.searchMeetings(query: "Uniquetermm-delete").count, 1)

        try db.deleteMeeting(id: "m-delete", audioRootDirectory: audioRoot)

        XCTAssertNil(try db.meeting(id: "m-delete"))
        XCTAssertTrue(try db.turns(meetingID: "m-delete").isEmpty, "Cascade delete removes turns")
        XCTAssertTrue(try db.searchMeetings(query: "Uniquetermm-delete").isEmpty, "FTS row removed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioRoot.appendingPathComponent("m-delete").path), "Raw audio permanently removed")
        // Other meetings and their audio remain untouched.
        XCTAssertNotNil(try db.meeting(id: "m-keep"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioRoot.appendingPathComponent("m-keep/remote-00001.caf").path))
        XCTAssertEqual(try db.turns(meetingID: "m-keep").count, 1)
    }

    @MainActor
    func testFullUninstallWipeRequiresConfirmationAndRemovesEverything() throws {
        let root = try makeTempDirectory()
        let dbPath = root.appendingPathComponent("openwispr.sqlite")
        let db = try DatabaseManager(url: dbPath)
        let audioDir = root.appendingPathComponent("audio/m-1", isDirectory: true)
        try FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
        try Data(repeating: 0x22, count: 200_000).write(to: audioDir.appendingPathComponent("remote-00001.caf"))
        let modelsDir = root.appendingPathComponent("models/qwen3-4b-4bit", isDirectory: true)
        try FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        try Data(repeating: 0x33, count: 600_000).write(to: modelsDir.appendingPathComponent("model.safetensors"))
        _ = try db.insertMeeting(Meeting(id: "m-1", title: "Design review", platform: .zoom, startedAt: 100, endedAt: 400, status: .completed, audioDir: audioDir.path))
        try db.insertTurn(Turn(id: "t-1", meetingID: "m-1", channel: .remote, speakerName: "Priya Patel", startMs: 0, endMs: 100, text: "hello"))
        _ = try db.addDictionaryEntry(misspelling: "whisper flow", replacement: "Wispr Flow")
        try db.saveVoiceprint(Voiceprint(id: "vp-1", displayName: "Priya Patel", embedding: Voiceprint.encode(vector: [1, 0]), sampleCount: 1, createdAt: 1, updatedAt: 1))
        try db.ignoreApp(bundleID: "com.tinyspeck.slackmacgap")

        let keychain = InMemoryKeychainStore()
        let client = OptionalBYOClient(transport: MockBYOTransport(), keychain: keychain, sleep: { _ in })
        try client.saveAPIKey("sk-ant-1", for: .anthropic)
        try client.saveAPIKey("sk-openai-1", for: .openAICompatible)

        let defaults = makeDefaults()
        let settingsStore = BYOSettingsStore(defaults: defaults)
        settingsStore.summarySelection = .anthropic
        settingsStore.endpoint(for: .anthropic)
        defaults.set("saved", forKey: "com.openwispr.customKey")
        defaults.set("keep-me", forKey: "unrelated.setting")
        let launchAtLogin = FakeLaunchAtLogin(isEnabled: true)

        var wipeCallbacks: [WipeSummary] = []
        let vm = SettingsViewModel(
            database: db,
            keychain: keychain,
            settingsStore: settingsStore,
            defaults: defaults,
            dataRoot: root,
            client: client,
            launchAtLogin: launchAtLogin,
            onHotkeysChanged: { _ in },
            onPreferencesChanged: {},
            onWipeCompleted: { wipeCallbacks.append($0) }
        )
        XCTAssertEqual(vm.savedVoiceprints.count, 1, "Settings loads saved voiceprints")

        // Requesting wipe shows the confirmation modal + exact footprint but deletes NOTHING yet.
        vm.requestWipe()
        XCTAssertTrue(vm.showWipeConfirmation)
        XCTAssertGreaterThanOrEqual(vm.footprintBytes, 800_000)
        XCTAssertFalse(vm.footprintLabel.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path), "Nothing is removed before confirmation")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dbPath.path))
        XCTAssertFalse(keychain.isEmpty)
        XCTAssertEqual(defaults.string(forKey: "com.openwispr.customKey"), "saved")
        XCTAssertTrue(launchAtLogin.isEnabled)
        XCTAssertNotNil(try db.meeting(id: "m-1"))

        // Cancelling leaves everything intact.
        vm.cancelWipe()
        XCTAssertFalse(vm.showWipeConfirmation)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path))

        // Confirmed wipe removes models, SQLite DB, audio, Keychain keys, preferences, and Login Item.
        vm.requestWipe()
        let summary = try XCTUnwrap(vm.confirmWipe())
        XCTAssertFalse(vm.showWipeConfirmation)
        XCTAssertTrue(summary.removedDataDirectory)
        XCTAssertTrue(summary.removedDatabase)
        XCTAssertGreaterThanOrEqual(summary.removedKeychainItems, 2)
        XCTAssertTrue(summary.removedLoginItem)
        XCTAssertTrue(summary.removedDefaults)
        XCTAssertGreaterThanOrEqual(summary.freedBytes, 800_000)
        XCTAssertEqual(vm.lastWipeSummary, summary)
        XCTAssertEqual(wipeCallbacks, [summary])
        XCTAssertTrue(vm.savedVoiceprints.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path), "Application Support data directory removed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dbPath.path), "SQLite database removed")
        XCTAssertTrue(keychain.isEmpty, "All BYO Keychain items deleted")
        XCTAssertNil(defaults.string(forKey: "com.openwispr.customKey"))
        XCTAssertNil(defaults.string(forKey: AppPreferenceKeys.byoSummaryProvider))
        XCTAssertEqual(defaults.string(forKey: "unrelated.setting"), "keep-me", "Unrelated preferences are preserved")
        XCTAssertFalse(launchAtLogin.isEnabled, "Login Item unregistered")
        XCTAssertEqual(vm.privacyStatus, .localOnly)

        // Second wipe is idempotent and doesn't throw.
        let second = try XCTUnwrap(vm.confirmWipe())
        XCTAssertFalse(second.removedDataDirectory)
        XCTAssertEqual(second.removedKeychainItems, 0)
    }

    @MainActor
    func testWipeStopsCaptureBeforeDeletingAndSurfacesKeychainFailures() throws {
        // Pre-wipe hook must run while data still exists (capture stopped first).
        let root = try makeTempDirectory()
        let db = try DatabaseManager(url: root.appendingPathComponent("openwispr.sqlite"))
        let keychain = InMemoryKeychainStore()
        let defaults = makeDefaults()
        let audio = root.appendingPathComponent("audio/m-1", isDirectory: true)
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 64).write(to: audio.appendingPathComponent("remote-00001.caf"))
        _ = try db.insertMeeting(Meeting(id: "m-1", title: "Call", platform: .zoom, startedAt: 0, endedAt: 10, status: .completed, audioDir: audio.path))
        var hookSawDataBeforeDeletion = false
        var hookCalls = 0
        let vm = SettingsViewModel(
            database: db,
            keychain: keychain,
            settingsStore: BYOSettingsStore(defaults: defaults),
            defaults: defaults,
            dataRoot: root,
            client: OptionalBYOClient(transport: MockBYOTransport(), keychain: keychain, sleep: { _ in }),
            launchAtLogin: FakeLaunchAtLogin(isEnabled: false),
            onHotkeysChanged: { _ in },
            onPreferencesChanged: {},
            onWipeWillBegin: {
                hookCalls += 1
                hookSawDataBeforeDeletion = FileManager.default.fileExists(atPath: root.path)
            },
            onWipeCompleted: { _ in }
        )
        let summary = try XCTUnwrap(vm.confirmWipe())
        XCTAssertEqual(hookCalls, 1)
        XCTAssertTrue(hookSawDataBeforeDeletion, "stop-capture hook must run before files are deleted")
        XCTAssertTrue(summary.removedDataDirectory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))

        // A Keychain failure aborts the wipe before deleting local data and surfaces an error.
        final class FailingKeychain: KeychainStore, @unchecked Sendable {
            func save(data: Data, service: String, account: String) throws {}
            func load(service: String, account: String) -> Data? { nil }
            func delete(service: String, account: String) throws {}
            func deleteAll(service: String) throws -> Int { throw KeychainError.osStatus(-1) }
        }
        let failingRoot = try makeTempDirectory()
        let failingDB = try DatabaseManager(url: failingRoot.appendingPathComponent("openwispr.sqlite"))
        let failingDefaults = makeDefaults()
        let failingVM = SettingsViewModel(
            database: failingDB,
            keychain: FailingKeychain(),
            settingsStore: BYOSettingsStore(defaults: failingDefaults),
            defaults: failingDefaults,
            dataRoot: failingRoot,
            client: OptionalBYOClient(transport: MockBYOTransport(), keychain: FailingKeychain(), sleep: { _ in }),
            launchAtLogin: FakeLaunchAtLogin(isEnabled: false),
            onHotkeysChanged: { _ in },
            onPreferencesChanged: {},
            onWipeWillBegin: {},
            onWipeCompleted: { _ in }
        )
        XCTAssertNil(failingVM.confirmWipe())
        XCTAssertNotNil(failingVM.errorMessage)
        XCTAssertTrue(FileManager.default.fileExists(atPath: failingRoot.path), "Data must not be deleted when Keychain cleanup fails")
    }

    func testRetentionNeverPurgesInterruptedMeetings() throws {
        let root = try makeTempDirectory()
        let db = try DatabaseManager(url: root.appendingPathComponent("openwispr.sqlite"))
        let now: Int64 = 1_700_000_000_000
        let day: Int64 = 24 * 60 * 60 * 1000
        let interruptedDir = root.appendingPathComponent("audio/m-interrupted", isDirectory: true)
        try FileManager.default.createDirectory(at: interruptedDir, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 16).write(to: interruptedDir.appendingPathComponent("remote-00001.caf"))
        _ = try db.insertMeeting(Meeting(id: "m-interrupted", title: "Crash call", platform: .zoom, startedAt: now - 20 * day - 60_000, endedAt: nil, status: .interrupted, audioDir: interruptedDir.path))
        let service = AudioRetentionService(database: db, dataRoot: root)
        XCTAssertEqual(service.purgeExpiredAudio(now: now, policy: .fourteenDays), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: interruptedDir.path), "Recoverable interrupted audio must not be purged")
        XCTAssertNil(try db.meeting(id: "m-interrupted")?.audioDeletedAt)
    }

    func testBYOTransportBlocksRedirectsAndSourceGuards() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let contracts = try String(contentsOf: repoRoot.appendingPathComponent("Sources/OpenWisprCore/ML/BYOContracts.swift"), encoding: .utf8)
        XCTAssertTrue(contracts.contains("willPerformHTTPRedirection"))
        XCTAssertTrue(contracts.contains("completionHandler(nil)"))
        let engine = try String(contentsOf: repoRoot.appendingPathComponent("Sources/OpenWisprCore/Audio/MeetingAudioEngine.swift"), encoding: .utf8)
        XCTAssertTrue(engine.contains("tapDescription.isExclusive = true"), "Exclude-self tap must be exclusive")
        XCTAssertFalse(engine.contains("tapDescription.isExclusive = false"))
        XCTAssertTrue(engine.contains("mNumberChannels"), "Stereo buffers must be downmixed per channel")
        let appDelegate = try String(contentsOf: repoRoot.appendingPathComponent("Sources/OpenWisprCore/App/AppDelegate.swift"), encoding: .utf8)
        XCTAssertTrue(appDelegate.contains("HotkeyCoordinator(model: model, configuration: currentHotkeyConfiguration())"), "Saved hotkey config must be applied at launch")
        XCTAssertTrue(appDelegate.contains("attemptHotkeyStart()"))
        XCTAssertTrue(appDelegate.contains("hotkeyCoordinator?.start()"), "Re-verify must restart dictation listener")
        XCTAssertTrue(appDelegate.contains("refreshMLServicesAfterModelDownload()"))
        let manifest = try String(contentsOf: repoRoot.appendingPathComponent("Sources/OpenWisprKit/Onboarding/ModelManifest.swift"), encoding: .utf8)
        XCTAssertFalse(manifest.contains("?? .module"), "Model manifest must not rely on Bundle.module inside a packaged .app")
        XCTAssertFalse(manifest.contains("bundle ?? .module"))
        XCTAssertTrue(manifest.contains("Contents/Resources/OpenWispr_OpenWisprKit.bundle"))
    }

    // MARK: - Audio retention

    func testAudioRetentionPolicyPurgesExpiredAudioKeepingTranscripts() throws {
        let root = try makeTempDirectory()
        let db = try DatabaseManager(url: root.appendingPathComponent("openwispr.sqlite"))
        let audioRoot = root.appendingPathComponent("audio", isDirectory: true)
        let now: Int64 = 1_700_000_000_000
        let day: Int64 = 24 * 60 * 60 * 1000

        func seedMeeting(id: String, endedDaysAgo: Int64, term: String) throws -> URL {
            let endedAt = now - endedDaysAgo * day
            let dir = audioRoot.appendingPathComponent(id, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(repeating: 0x44, count: 32).write(to: dir.appendingPathComponent("you-00001.caf"))
            _ = try db.insertMeeting(Meeting(id: id, title: "Meeting \(id)", platform: .zoom, startedAt: endedAt - 60_000, endedAt: endedAt, status: .completed, audioDir: dir.path))
            try db.insertTurn(Turn(id: "t-\(id)", meetingID: id, channel: .remote, speakerName: "Priya Patel", startMs: 0, endMs: 1000, text: "Searchable term \(term)"))
            return dir
        }

        let oldDir = try seedMeeting(id: "m-old", endedDaysAgo: 20, term: "RetentionOld")
        let recentDir = try seedMeeting(id: "m-recent", endedDaysAgo: 2, term: "RetentionRecent")

        let service = AudioRetentionService(database: db, dataRoot: root)
        // Default policy is 14 days.
        let defaults = makeDefaults()
        XCTAssertEqual(AudioRetentionPolicy.current(defaults: defaults), .fourteenDays)
        AudioRetentionPolicy.set(.forever, defaults: defaults)
        XCTAssertEqual(AudioRetentionPolicy.current(defaults: defaults), .forever)
        XCTAssertEqual(AudioRetentionPolicy.fourteenDays.retentionIntervalMs, 14 * day)
        XCTAssertEqual(AudioRetentionPolicy.immediate.retentionIntervalMs, 0)
        XCTAssertNil(AudioRetentionPolicy.forever.retentionIntervalMs)

        // Forever: nothing purged.
        XCTAssertEqual(service.purgeExpiredAudio(now: now, policy: .forever), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldDir.path))

        // 14 days: only the 20-day-old audio is removed; SQLite transcript remains searchable.
        XCTAssertEqual(service.purgeExpiredAudio(now: now, policy: .fourteenDays), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldDir.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recentDir.path))
        let oldMeeting = try XCTUnwrap(try db.meeting(id: "m-old"))
        XCTAssertEqual(oldMeeting.audioDeletedAt, now)
        XCTAssertEqual(try db.turns(meetingID: "m-old").count, 1, "Transcripts stay intact after audio purge")
        XCTAssertEqual(try db.searchMeetings(query: "RetentionOld").map(\.meeting.id), ["m-old"])
        XCTAssertNil(try db.meeting(id: "m-recent")?.audioDeletedAt)

        // Immediate: purges the recent audio too, keeping transcript.
        XCTAssertEqual(service.purgeExpiredAudio(now: now, policy: .immediate), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recentDir.path))
        XCTAssertNotNil(try db.meeting(id: "m-recent")?.audioDeletedAt)
        XCTAssertEqual(try db.turns(meetingID: "m-recent").count, 1)
        // Already-purged meetings are skipped.
        XCTAssertEqual(service.purgeExpiredAudio(now: now, policy: .immediate), 0)
    }

    // MARK: - BYO store honesty & packaging

    func testBYOSettingsStoreHonestyAndKeyIsolation() throws {
        let defaults = makeDefaults()
        let keychain = InMemoryKeychainStore()
        let store = BYOSettingsStore(defaults: defaults)

        XCTAssertEqual(store.privacyStatus(keychain: keychain), .localOnly)
        XCTAssertEqual(BYOProvider.anthropic.keychainService, "com.openwispr.app.byo.anthropic")
        XCTAssertEqual(BYOProvider.openAICompatible.keychainService, "com.openwispr.app.byo.openai-compatible")
        XCTAssertEqual(BYOProvider.ollama.keychainService, "com.openwispr.app.byo.ollama")

        // Validated flag without a Keychain key must NOT activate a cloud provider.
        store.setEndpoint(BYOProvider.anthropic.defaultEndpoint, for: .anthropic)
        store.setModelName(BYOProvider.anthropic.defaultModelName, for: .anthropic)
        store.setValidated(provider: .anthropic, endpoint: BYOProvider.anthropic.defaultEndpoint, modelName: BYOProvider.anthropic.defaultModelName)
        store.summarySelection = .anthropic
        XCTAssertFalse(store.isProviderActive(.anthropic, keychain: keychain))
        XCTAssertEqual(store.privacyStatus(keychain: keychain), .localOnly)
        XCTAssertNil(store.config(for: .anthropic, keychain: keychain))

        // Adding the Keychain key activates it and switches the badge honestly.
        try keychain.save(data: Data("sk-ant".utf8), service: BYOProvider.anthropic.keychainService, account: OptionalBYOClient.keychainAccount)
        XCTAssertTrue(store.isProviderActive(.anthropic, keychain: keychain))
        let summaryOnly = store.privacyStatus(keychain: keychain)
        XCTAssertEqual(summaryOnly, .byo(summaryProvider: "Anthropic", dictationProvider: nil))
        XCTAssertEqual(summaryOnly.pillText, "Summaries: Anthropic")

        store.dictationSelection = .anthropic
        let both = store.privacyStatus(keychain: keychain)
        XCTAssertEqual(both, .byo(summaryProvider: "Anthropic", dictationProvider: "Anthropic"))
        XCTAssertEqual(both.pillText, "Summaries: Anthropic · Dictation: Anthropic")
        XCTAssertFalse(both.isLocalOnly)
        let config = try XCTUnwrap(store.config(for: .anthropic, keychain: keychain))
        XCTAssertEqual(config.apiKey, "sk-ant")
        XCTAssertEqual(config.endpoint, "https://api.anthropic.com/v1")
        XCTAssertEqual(config.modelName, "claude-sonnet-4-6")

        // Changing the endpoint invalidates validation until re-probed.
        store.setEndpoint("https://api.anthropic.com/v2", for: .anthropic)
        XCTAssertFalse(store.isProviderActive(.anthropic, keychain: keychain))
        XCTAssertEqual(store.privacyStatus(keychain: keychain), .localOnly)
        store.setEndpoint(BYOProvider.anthropic.defaultEndpoint, for: .anthropic)
        XCTAssertTrue(store.isProviderActive(.anthropic, keychain: keychain))

        // Ollama (loopback local) requires no key once validated.
        store.setEndpoint(BYOProvider.ollama.defaultEndpoint, for: .ollama)
        store.setModelName(BYOProvider.ollama.defaultModelName, for: .ollama)
        store.setValidated(provider: .ollama, endpoint: BYOProvider.ollama.defaultEndpoint, modelName: BYOProvider.ollama.defaultModelName)
        store.summarySelection = .ollama
        store.dictationSelection = .local
        XCTAssertTrue(store.isProviderActive(.ollama, keychain: keychain))
        XCTAssertEqual(store.privacyStatus(keychain: keychain), .byo(summaryProvider: "Ollama", dictationProvider: nil))

        // API keys never enter UserDefaults.
        let defaultsDump = defaults.dictionaryRepresentation().keys.joined(separator: " ")
        XCTAssertFalse(defaultsDump.contains("sk-ant-"))
        for value in defaults.dictionaryRepresentation().values {
            XCTAssertFalse("\(value)".contains("sk-ant"), "API key must never be written to UserDefaults")
        }

        // clearAll wipes com.openwispr.* keys only.
        defaults.set("keep", forKey: "unrelated.preference")
        store.clearAll()
        XCTAssertNil(defaults.string(forKey: AppPreferenceKeys.byoSummaryProvider))
        XCTAssertNil(defaults.object(forKey: "com.openwispr.byo.anthropic.validated"))
        XCTAssertEqual(defaults.string(forKey: "unrelated.preference"), "keep")
    }

    func testReleasePackagingScriptsAndBundleMetadata() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let fileManager = FileManager.default
        for script in ["dev-bundle.sh", "build-dmg.sh", "notarize.sh", "open-wispr.rb", "dev-bundle.sh"] {
            let url = repoRoot.appendingPathComponent("Scripts/\(script)")
            XCTAssertTrue(fileManager.fileExists(atPath: url.path), "Missing Scripts/\(script)")
        }
        let devBundle = try String(contentsOf: repoRoot.appendingPathComponent("Scripts/dev-bundle.sh"), encoding: .utf8)
        XCTAssertTrue(devBundle.contains("OpenWispr.entitlements"))
        XCTAssertTrue(devBundle.contains("codesign"))
        XCTAssertTrue(devBundle.contains("OpenWispr.app"))

        let buildDMG = try String(contentsOf: repoRoot.appendingPathComponent("Scripts/build-dmg.sh"), encoding: .utf8)
        XCTAssertTrue(buildDMG.contains("hdiutil create"))
        XCTAssertTrue(buildDMG.contains("Developer ID"))
        XCTAssertTrue(buildDMG.contains("shasum -a 256"))

        let notarize = try String(contentsOf: repoRoot.appendingPathComponent("Scripts/notarize.sh"), encoding: .utf8)
        XCTAssertTrue(notarize.contains("notarytool submit"))
        XCTAssertTrue(notarize.contains("stapler staple"))

        let cask = try String(contentsOf: repoRoot.appendingPathComponent("Scripts/open-wispr.rb"), encoding: .utf8)
        XCTAssertTrue(cask.contains("zap trash:"))
        XCTAssertTrue(cask.contains("~/Library/Application Support/OpenWispr"))
        XCTAssertTrue(cask.contains("~/Library/Preferences/com.openwispr.app.plist"))
        XCTAssertTrue(cask.contains("depends_on arch: :arm64"))
        XCTAssertTrue(cask.contains("sha256"))

        let infoPlist = try String(contentsOf: repoRoot.appendingPathComponent("Resources/Info.plist"), encoding: .utf8)
        XCTAssertTrue(infoPlist.contains("<string>com.openwispr.app</string>"))
        XCTAssertTrue(infoPlist.contains("<string>14.2</string>"))
        XCTAssertTrue(infoPlist.contains("NSMicrophoneUsageDescription"))
        XCTAssertTrue(infoPlist.contains("NSAudioCaptureUsageDescription"))
        XCTAssertTrue(infoPlist.contains("NSCalendarsUsageDescription"))
        XCTAssertTrue(infoPlist.contains("NSAppleEventsUsageDescription"))

        let entitlements = try String(contentsOf: repoRoot.appendingPathComponent("Resources/OpenWispr.entitlements"), encoding: .utf8)
        XCTAssertTrue(entitlements.contains("com.apple.security.app-sandbox"))
        XCTAssertTrue(entitlements.contains("com.apple.security.device.audio-input"))
        XCTAssertTrue(entitlements.contains("com.apple.security.automation.apple-events"))
    }

    func testAnEndpointWithOnlyAPasswordIsRejected() {
        for endpoint in ["https://:SECRET@host", "https://user:SECRET@host", "http://:SECRET@localhost:11434"] {
            XCTAssertFalse(BYOEndpointValidator.validate(endpoint).isValid, endpoint)
        }
        XCTAssertTrue(BYOEndpointValidator.validate("https://host").isValid)
    }

    func testAReplyThatWasCutOffIsNotTypedIntoADictation() async throws {
        let keychain = InMemoryKeychainStore()
        let settings = BYOSettingsStore(defaults: makeDefaults())
        let transport = MockBYOTransport()
        let client = OptionalBYOClient(transport: transport, keychain: keychain, sleep: { _ in })
        let cleaner = BYODictationCleaner(client: client, settings: settings, keychain: keychain, localFallback: FakeLocalCleaner(text: "local text"))
        let raw = "please send the report to Anna before Friday 2026-12-30, 14:00"
        let bodies: [(BYOProvider, String)] = [
            (.ollama, #"{"choices":[{"finish_reason":"length","message":{"role":"assistant","content":"please send the report to Anna before"}}]}"#),
            (.anthropic, #"{"stop_reason":"max_tokens","content":[{"type":"text","text":"please send the report to Anna before"}]}"#)
        ]
        for (provider, body) in bodies {
            try client.saveAPIKey("k", for: provider)
            settings.setValidated(provider: provider, endpoint: provider.defaultEndpoint, modelName: provider.defaultModelName)
            settings.dictationSelection = BYOProviderSelection(provider: provider)
            transport.enqueue(.http(status: 200, body: body))
            let text = try await cleaner.clean(rawText: raw, dictionary: [])
            XCTAssertEqual(text, "local text", provider.title)
            let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(transport.calls.last?.request.httpBody)) as? [String: Any])
            XCTAssertGreaterThanOrEqual(sent["max_tokens"] as? Int ?? 0, raw.utf8.count)
        }
        // A cut answer in Ask or a summary is still worth showing.
        transport.enqueue(.http(status: 200, body: bodies[0].1))
        let config = BYOProviderConfig(provider: .ollama, endpoint: BYOProvider.ollama.defaultEndpoint, modelName: "m", apiKey: "")
        let routing = SummaryRoutingGenerator(client: client, config: config, local: CountingGenerator(response: "LOCAL"))
        let answer = try await routing.generate(systemPrompt: "s", userPrompt: "u", maxTokens: 32)
        XCTAssertEqual(answer, "please send the report to Anna before")
        XCTAssertEqual(transport.calls.last?.timeout, OptionalBYOClient.longRequestTimeout)
    }

    func testAServerThatTricklesBytesStillTimesOut() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let ready = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.send(content: Data("HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\n".utf8), completion: .idempotent)
            for step in 1...20 {
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.3 * Double(step)) {
                    connection.send(content: Data(" ".utf8), completion: .idempotent)
                }
            }
        }
        listener.start(queue: .global())
        defer { listener.cancel() }
        await fulfillment(of: [ready], timeout: 5)
        let port = try XCTUnwrap(listener.port).rawValue
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/"))
        let start = Date()
        do {
            _ = try await URLSessionBYOTransport().send(URLRequest(url: url), timeout: 1)
            XCTFail("The reply never ends")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testAThinkBlockFromAProviderIsRemoved() async throws {
        let transport = MockBYOTransport()
        let client = OptionalBYOClient(transport: transport, keychain: InMemoryKeychainStore(), sleep: { _ in })
        let config = BYOProviderConfig(provider: .ollama, endpoint: "http://localhost:11434/v1", modelName: "qwen3:4b", apiKey: "")
        transport.enqueue(.http(status: 200, body: sampleOpenAIBody("<think>\n\n</think>\n\nPlease send the report.")))
        let outcome = try await client.completeOrFallback(systemPrompt: nil, userPrompt: "x", maxTokens: 64, config: config) { "local" }
        XCTAssertEqual(outcome.text, "Please send the report.")
        XCTAssertFalse(outcome.usedFallback)
    }

    func testAPastedModelNameIsSentWithoutItsSpaces() throws {
        let config = BYOProviderConfig(provider: .ollama, endpoint: "http://localhost:11434/v1", modelName: " qwen3:4b \n", apiKey: "")
        let request = try BYORequestBuilder.build(config: config, systemPrompt: nil, messages: [BYOChatMessage(role: "user", content: "hi")], maxTokens: 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "qwen3:4b", "The check uses this name too")
    }

    func testAWebPageIsNotAWorkingProvider() async throws {
        let transport = MockBYOTransport()
        let client = OptionalBYOClient(transport: transport, keychain: InMemoryKeychainStore(), sleep: { _ in })
        try client.saveAPIKey("sk-old", for: .openAICompatible)
        transport.enqueue(.http(status: 200, body: "<html>ok</html>"))
        let page = await client.validateAndSave(provider: .openAICompatible, endpoint: "https://example.com/v1", modelName: "m", apiKey: "sk-new")
        XCTAssertFalse(page.isSuccess)
        XCTAssertEqual(client.loadAPIKey(for: .openAICompatible), "sk-old")
        // One token can be too few for any text.
        transport.enqueue(.http(status: 200, body: #"{"choices":[{"message":{"role":"assistant","content":null}}]}"#))
        let empty = await client.validateAndSave(provider: .openAICompatible, endpoint: "https://example.com/v1", modelName: "m", apiKey: "sk-new")
        XCTAssertTrue(empty.isSuccess)
    }

    @MainActor
    func testTheNoSystemAudioMessageFitsThePill() {
        let message = DualChannelAudioEngine.noSystemAudio
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let width = FlowBarMetrics.size(for: .toast(message)).width - 28
        let box = (message as NSString).boundingRect(
            with: NSSize(width: width, height: 1000), options: [.usesLineFragmentOrigin], attributes: [.font: font]
        )
        let lines = (box.height / NSLayoutManager().defaultLineHeight(for: font)).rounded()
        XCTAssertLessThanOrEqual(lines, 2, "The pill shows two lines")
    }
}
