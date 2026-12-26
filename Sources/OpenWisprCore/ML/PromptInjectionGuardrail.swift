import Foundation

public enum GuardrailReason: Equatable, Sendable {
    case tokenDivergence(rawTokens: Int, cleanedTokens: Int)
    case refusalPrefix(String)
    case emptyOutput
}

public enum GuardrailDecision: Equatable, Sendable {
    case accept(String)
    case fallbackToRaw(GuardrailReason)

    public var acceptedText: String? {
        if case let .accept(text) = self { return text }
        return nil
    }

    public var didFallback: Bool {
        if case .fallbackToRaw = self { return true }
        return false
    }
}

/// Dictation prompt-injection guardrail (REQ-006 / TEST-004).
///
/// If LLM cleanup output exceeds `1.5×` the raw ASR whitespace-token count (for
/// utterances of `>= 5` words), is empty, or starts with an AI refusal prefix,
/// the LLM output is discarded and dictionary-corrected raw ASR text is inserted.
public enum PromptInjectionGuardrail {
    public static let maxTokenRatio: Double = 1.5
    public static let minimumRawTokensForRatioCheck = 5

    public static let refusalPrefixes: [String] = [
        "As an AI",
        "As a language model",
        "I cannot",
        "I can't",
        "I'm sorry, I can't",
        "I'm sorry, I cannot",
        "I apologize",
        "Sorry, I can't",
        "I am unable to"
    ]

    /// Whitespace-delimited token count used by the guardrail.
    public static func tokenCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }

    /// Escapes XML prompt delimiters so spoken text can never break out of
    /// `<dictation>` / `<dictionary>` blocks.
    public static func escapeDelimitedTags(_ text: String) -> String {
        var result = text
        for tag in ["dictation", "dictionary"] {
            result = result.replacingOccurrences(of: "</\(tag)>", with: "&lt;/\(tag)&gt;", options: [.caseInsensitive])
            result = result.replacingOccurrences(of: "<\(tag)>", with: "&lt;\(tag)&gt;", options: [.caseInsensitive])
        }
        return result
    }

    /// Normalizes curly typographic apostrophes/quotes for refusal-prefix matching.
    public static func normalizedForRefusalMatching(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
    }

    public static func evaluate(raw: String, cleaned: String) -> GuardrailDecision {
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .fallbackToRaw(.emptyOutput)
        }

        let lowered = normalizedForRefusalMatching(trimmed)
        if let prefix = refusalPrefixes.first(where: { lowered.hasPrefix(normalizedForRefusalMatching($0)) }) {
            return .fallbackToRaw(.refusalPrefix(prefix))
        }

        let rawTokens = tokenCount(raw)
        let cleanedTokens = tokenCount(trimmed)
        if rawTokens >= minimumRawTokensForRatioCheck,
           Double(cleanedTokens) > Double(rawTokens) * maxTokenRatio {
            return .fallbackToRaw(.tokenDivergence(rawTokens: rawTokens, cleanedTokens: cleanedTokens))
        }
        return .accept(trimmed)
    }
}
