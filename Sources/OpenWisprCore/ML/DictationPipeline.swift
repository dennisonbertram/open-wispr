import Foundation

public enum DictationEngineError: Error, Equatable, LocalizedError, Sendable {
    case modelsNotInstalled(String)
    case emptyAudio
    case modelLoadFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .modelsNotInstalled(name):
            return "\(name) is not downloaded yet. Open Settings → Local Models or finish onboarding to download it."
        case .emptyAudio:
            return "No audio was captured. Check Microphone permission and try again."
        case let .modelLoadFailed(reason):
            return "Failed to load local model: \(reason)"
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
}

/// Local LLM cleanup contract (`mlx-swift-lm` Qwen3-4B 4-bit on the Metal GPU).
public protocol DictationCleaning: Sendable {
    /// Cleans raw ASR text using `/no_think` + `<dictionary>` hints.
    func clean(rawText: String, dictionary: [DictionaryEntry]) async throws -> String
    /// Unloads the model when idle beyond the 15-minute residency window.
    func unloadIfIdle() async
}

public extension DictationCleaning {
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
        let rawCorrected = PersonalDictionaryEngine.apply(to: raw, entries: activeEntries)

        guard !rawOnly, let cleaner else {
            return DictationResult(
                rawText: raw,
                cleanedText: rawCorrected,
                usedLLM: false,
                guardrailFallback: false,
                guardrailReason: nil,
                dictionaryApplied: rawCorrected != raw
            )
        }

        let cleanedRaw: String
        do {
            let cleaned = try await cleaner.clean(rawText: raw, dictionary: activeEntries)
            // Eject echoed `<dictionary>` / `<dictation>` wrapper blocks so tag
            // garbage can never be inserted; empty results hit `.emptyOutput`.
            cleanedRaw = MLXQwenCleaner.stripPromptWrapperTags(cleaned)
        } catch {
            logger.log(.inference, detail: "cleaner failed -> raw fallback")
            return DictationResult(
                rawText: raw,
                cleanedText: rawCorrected,
                usedLLM: false,
                guardrailFallback: true,
                guardrailReason: nil,
                dictionaryApplied: rawCorrected != raw
            )
        }

        switch PromptInjectionGuardrail.evaluate(raw: raw, cleaned: cleanedRaw) {
        case let .accept(accepted):
            let final = PersonalDictionaryEngine.apply(to: accepted, entries: activeEntries)
            logger.log(.inference, detail: "llm cleanup accepted")
            return DictationResult(
                rawText: raw,
                cleanedText: final,
                usedLLM: true,
                guardrailFallback: false,
                guardrailReason: nil,
                dictionaryApplied: final != accepted || rawCorrected != raw
            )
        case let .fallbackToRaw(reason):
            logger.log(.inference, detail: "guardrail fallback -> raw")
            return DictationResult(
                rawText: raw,
                cleanedText: rawCorrected,
                usedLLM: false,
                guardrailFallback: true,
                guardrailReason: reason,
                dictionaryApplied: rawCorrected != raw
            )
        }
    }

    /// Periodic hook to unload idle models (`15 min` → `< 150 MB` idle RSS).
    public func unloadIdleModels() async {
        await cleaner?.unloadIfIdle()
    }
}
