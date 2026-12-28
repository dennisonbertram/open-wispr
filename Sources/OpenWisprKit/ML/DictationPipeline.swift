import Foundation

public enum DictationEngineError: Error, Equatable, LocalizedError, Sendable {
    case modelsNotInstalled(String)
    case emptyAudio
    case modelLoadFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .modelsNotInstalled(name):
            return "\(name) isn’t downloaded yet. Open Settings, then Setup & Permissions, to get it."
        case .emptyAudio:
            return "No audio was captured. Check Microphone permission and try again."
        case let .modelLoadFailed(reason):
            return "Couldn’t load the model: \(reason)"
        }
    }
}

/// Result of one push-to-talk dictation pass.
public struct DictationResult: Equatable, Sendable {
    public let rawText: String
    public let cleanedText: String
    public let usedLLM: Bool
    public let guardrailFallback: Bool
    public let guardrailReason: GuardrailReason?
    public let dictionaryApplied: Bool

    public init(
        rawText: String,
        cleanedText: String,
        usedLLM: Bool,
        guardrailFallback: Bool,
        guardrailReason: GuardrailReason?,
        dictionaryApplied: Bool
    ) {
        self.rawText = rawText
        self.cleanedText = cleanedText
        self.usedLLM = usedLLM
        self.guardrailFallback = guardrailFallback
        self.guardrailReason = guardrailReason
        self.dictionaryApplied = dictionaryApplied
    }
}

/// Local ASR contract (`FluidAudio` Parakeet-TDT-0.6B-v3 on the ANE).
public protocol DictationTranscribing: Sendable {
    func transcribe(samples: [Float]) async throws -> String
    /// Loads the model ahead of use.
    func prepare() async
}

public extension DictationTranscribing {
    func prepare() async {}
}

/// How long unused models stay in memory.
package enum ModelResidency {
    /// Reloading makes the next dictation wait, so Macs with plenty of memory keep the models all day.
    package static let idleTimeoutMs: Int64 = ProcessInfo.processInfo.physicalMemory >= 32 << 30
        ? 12 * 60 * 60 * 1000
        : 15 * 60 * 1000
}

/// Local LLM cleanup contract (`mlx-swift-lm` Qwen3-4B 4-bit on the Metal GPU).
public protocol DictationCleaning: Sendable {
    /// Cleans raw ASR text using `/no_think` + `<dictionary>` hints.
    func clean(rawText: String, dictionary: [DictionaryEntry]) async throws -> String
    /// Loads the model ahead of use.
    func prepare(dictionary: [DictionaryEntry]) async
    /// Unloads the model when idle beyond the residency window.
    func unloadIfIdle() async
}

public extension DictationCleaning {
    func prepare(dictionary: [DictionaryEntry]) async {}
    func unloadIfIdle() async {}
}

/// Orchestrates ASR → deterministic dictionary → optional Qwen3-4B cleanup →
/// prompt-injection guardrail → deterministic dictionary (`REQ-004`, `REQ-006`, `REQ-015`).
public final class DictationPipeline: Sendable {
    public let transcriber: any DictationTranscribing
    public let cleaner: (any DictationCleaning)?
    /// Loads active dictionary entries (`ORDER BY updated_at DESC LIMIT 200`).
    public let dictionaryProvider: @Sendable () async -> [DictionaryEntry]
    private let logger = PrivacyLogger(category: .ml)

    public init(
        transcriber: any DictationTranscribing,
        cleaner: (any DictationCleaning)?,
        dictionaryProvider: @escaping @Sendable () async -> [DictionaryEntry] = { [] }
    ) {
        self.transcriber = transcriber
        self.cleaner = cleaner
        self.dictionaryProvider = dictionaryProvider
    }

    /// Loads the models this dictation needs. Called at launch and on key-down, so loading
    /// happens while the user is still speaking.
    public func prepare(rawOnly: Bool) async {
        async let speech: Void = transcriber.prepare()
        if !rawOnly, let cleaner {
            await cleaner.prepare(dictionary: Array(await dictionaryProvider().prefix(PersonalDictionaryEngine.maxActiveEntries)))
        }
        await speech
    }

    /// Runs the full dictation pipeline for one utterance.
    ///
    /// `rawOnly == true` skips the LLM entirely (Raw ASR only, `< 200 ms`), but still
    /// applies deterministic Personal Dictionary rules.
    public func process(samples: [Float], rawOnly: Bool) async throws -> DictationResult {
        let raw = try await transcriber.transcribe(samples: samples)
        // An empty/whitespace-only transcript means there is nothing to clean;
        // never invoke Qwen (it can echo empty prompt wrappers back as text).
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return DictationResult(
                rawText: raw,
                cleanedText: "",
                usedLLM: false,
                guardrailFallback: false,
                guardrailReason: nil,
                dictionaryApplied: false
            )
        }
        let entries = await dictionaryProvider()
        let activeEntries = Array(entries.prefix(PersonalDictionaryEngine.maxActiveEntries))
        // "Skip AI cleanup" means the words exactly as heard.
        let tidied = rawOnly ? (text: raw, needsModel: false) : DictationTidier.tidy(raw, dictionary: activeEntries)
        let rawCorrected = PersonalDictionaryEngine.apply(to: tidied.text, entries: activeEntries)

        guard tidied.needsModel, let cleaner else {
            return DictationResult(
                rawText: raw,
                cleanedText: rawCorrected,
                usedLLM: false,
                guardrailFallback: false,
                guardrailReason: nil,
                dictionaryApplied: rawCorrected != tidied.text
            )
        }

        let cleanedRaw: String
        do {
            let cleaned = try await cleaner.clean(rawText: tidied.text, dictionary: activeEntries)
            // Eject echoed `<dictionary>` / `<dictation>` wrapper blocks so tag
            // garbage can never be inserted; empty results hit `.emptyOutput`.
            cleanedRaw = PromptInjectionGuardrail.stripPromptWrapperTags(cleaned)
        } catch {
            logger.log(.inference, detail: "cleaner failed -> raw fallback")
            return DictationResult(
                rawText: raw,
                cleanedText: rawCorrected,
                usedLLM: false,
                guardrailFallback: true,
                guardrailReason: nil,
                dictionaryApplied: rawCorrected != tidied.text
            )
        }

        var decision = PromptInjectionGuardrail.evaluate(raw: raw, cleaned: cleanedRaw)
        if case let .accept(accepted) = decision,
           let count = PromptInjectionGuardrail.newWords(raw: raw, cleaned: accepted, dictionary: activeEntries) {
            decision = .fallbackToRaw(.newWords(count))
        }
        switch decision {
        case let .accept(accepted):
            let final = PersonalDictionaryEngine.apply(to: accepted, entries: activeEntries)
            logger.log(.inference, detail: "llm cleanup accepted")
            return DictationResult(
                rawText: raw,
                cleanedText: final,
                usedLLM: true,
                guardrailFallback: false,
                guardrailReason: nil,
                dictionaryApplied: final != accepted || rawCorrected != tidied.text
            )
        case let .fallbackToRaw(reason):
            logger.log(.inference, detail: "guardrail fallback -> raw")
            return DictationResult(
                rawText: raw,
                cleanedText: rawCorrected,
                usedLLM: false,
                guardrailFallback: true,
                guardrailReason: reason,
                dictionaryApplied: rawCorrected != tidied.text
            )
        }
    }

    /// Periodic hook to unload idle models (`15 min` → `< 150 MB` idle RSS).
    public func unloadIdleModels() async {
        await cleaner?.unloadIfIdle()
    }
}
