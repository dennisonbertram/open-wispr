import Foundation

public enum GuardrailReason: Equatable, Sendable {
    case tokenDivergence(rawTokens: Int, cleanedTokens: Int)
    case refusalPrefix(String)
    case emptyOutput
    case newWords(Int)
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
        "I cannot help",
        "I cannot assist",
        "I cannot comply",
        "I cannot fulfill",
        "I cannot provide",
        "I cannot do that",
        "I can't help",
        "I can't assist",
        "I can't comply",
        "I can't fulfill",
        "I can't do that",
        "I'm sorry, I can't",
        "I'm sorry, I cannot",
        "I apologize, but I",
        "Sorry, I can't",
        "Sorry, I cannot",
        "I am unable to assist"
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

    /// Editing removes words. Many new ones mean the model answered or translated instead.
    /// Returns how many there are, or nil if the number is normal.
    static func newWords(raw: String, cleaned: String, dictionary: [DictionaryEntry]) -> Int? {
        func words(_ text: String) -> [String] {
            text.lowercased().filter { !"'’".contains($0) }.split { !($0.isLetter || $0.isNumber) }.map(String.init)
        }
        let known = Set(words(raw) + dictionary.flatMap { words($0.replacement) })
        let written = words(cleaned)
        let new = written.filter { !known.contains($0) }.count
        return new > max(2, written.count / 3) ? new : nil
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
