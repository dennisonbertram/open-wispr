import Foundation

/// Deterministic Personal Dictionary post-ASR replacement (REQ-015 / A-06).
///
/// * `misspelling != ""` → case-insensitive word-boundary replace with the exact `replacement`.
/// * `misspelling == ""` → case-insensitive match of `replacement` and its space-separated
///   camelCase form (e.g. `CoreAudio` also matches `core audio`), replaced with `replacement`.
/// * Single pass, longest pattern first, so replacements never cascade into each other.
public enum PersonalDictionaryEngine {
    public static let maxActiveEntries = 200

    public static func apply(to text: String, entries: [DictionaryEntry]) -> String {
        guard !text.isEmpty, !entries.isEmpty else { return text }

        var replacements: [String: String] = [:] // lowercased pattern -> exact replacement
        for entry in entries.prefix(maxActiveEntries) {
            let replacement = entry.replacement
            guard !replacement.isEmpty else { continue }
            let primaryPattern = entry.misspelling.isEmpty ? replacement : entry.misspelling
            addPattern(primaryPattern, replacement: replacement, into: &replacements)
            if entry.misspelling.isEmpty {
                let spaced = camelSpacedForm(replacement)
                if spaced.lowercased() != primaryPattern.lowercased() {
                    addPattern(spaced, replacement: replacement, into: &replacements)
                }
            }
        }
        // "Wispr" becomes "Open Wispr", but "Open Wispr" must not become "Open Open Wispr".
        for entry in entries.prefix(maxActiveEntries) where !entry.misspelling.isEmpty
            && entry.replacement.range(of: entry.misspelling, options: .caseInsensitive) != nil {
            addPattern(entry.replacement, replacement: entry.replacement, into: &replacements)
        }
        guard !replacements.isEmpty else { return text }

        let sortedPatterns = replacements.keys.sorted { left, right in
            if left.count != right.count { return left.count > right.count }
            return left < right
        }
        let alternation = sortedPatterns
            .map { NSRegularExpression.escapedPattern(for: $0) }
            .joined(separator: "|")
        let pattern = "(?i)(?<![\\p{L}\\p{N}_])(?:\(alternation))(?![\\p{L}\\p{N}_])"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }

        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return text }

        var result = ""
        var cursor = 0
        for match in matches {
            let range = match.range
            guard range.location >= cursor else { continue }
            result += nsText.substring(with: NSRange(location: cursor, length: range.location - cursor))
            let matched = nsText.substring(with: range)
            result += replacements[matched.lowercased()] ?? matched
            cursor = range.location + range.length
        }
        result += nsText.substring(from: cursor)
        return result
    }

    private static func addPattern(_ pattern: String, replacement: String, into map: inout [String: String]) {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let key = trimmed.lowercased()
        if map[key] == nil {
            map[key] = replacement
        }
    }

    /// `"CoreAudio"` → `"Core Audio"`, `"HTTPServer"` → `"HTTP Server"`, `"OpenWispr"` → `"Open Wispr"`.
    public static func camelSpacedForm(_ term: String) -> String {
        let characters = Array(term)
        var result = ""
        for (index, character) in characters.enumerated() {
            if index > 0, character.isUppercase {
                let previous = characters[index - 1]
                let next = index + 1 < characters.count ? characters[index + 1] : nil
                let previousIsLowerOrDigit = previous.isLowercase || previous.isNumber
                let acronymBoundary = previous.isUppercase && (next?.isLowercase ?? false)
                if previousIsLowerOrDigit || acronymBoundary {
                    result.append(" ")
                }
            }
            result.append(character)
        }
        return result
    }

    /// Vocabulary hints injected into `<dictionary>` context for LLM cleanup prompts.
    /// Capped at 200 entries (`ORDER BY updated_at DESC LIMIT 200` from SQLite).
    public static func vocabularyHints(entries: [DictionaryEntry], limit: Int = PersonalDictionaryEngine.maxActiveEntries) -> String {
        let cap = max(0, min(limit, maxActiveEntries))
        let active = entries.prefix(cap)
        var seen = Set<String>()
        var lines: [String] = []
        for entry in active {
            guard !entry.replacement.isEmpty else { continue }
            let line: String
            if entry.misspelling.isEmpty {
                line = entry.replacement
            } else {
                line = "\(entry.misspelling) -> \(entry.replacement)"
            }
            if seen.insert(line.lowercased()).inserted {
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n")
    }
}
