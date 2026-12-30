import Foundation

/// FTS5 query escaping and result shaping for `⌘K` meeting search (REQ-014).
public enum FTS5Query {
    /// Escapes arbitrary user input into a safe FTS5 MATCH expression.
    ///
    /// Each whitespace-delimited token is wrapped in double quotes (with embedded
    /// double quotes doubled) so FTS5 operators such as `OR`, `-`, `*`, `NEAR`, `:`
    /// and expressions like `C++` never raise syntax errors. Tokens that contain no
    /// letters or digits are dropped. Returns `nil` when no searchable token remains.
    public static func sanitizedMatchExpression(_ raw: String) -> String? {
        let tokens = raw
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { token in
                token.unicodeScalars.contains { scalar in
                    CharacterSet.alphanumerics.contains(scalar)
                }
            }
        guard !tokens.isEmpty else { return nil }
        return tokens
            .map { token in
                let escaped = token.replacingOccurrences(of: "\"", with: "\"\"", options: .literal)
                return "\"\(escaped)\""
            }
            .joined(separator: " ")
    }

    /// Lowercased searchable tokens used for highlighting the matching turn.
    public static func highlightTokens(_ raw: String) -> [String] {
        raw
            .split(whereSeparator: { $0.isWhitespace })
            .map { $0.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted) }
            .filter { !$0.isEmpty }
    }
}

/// A single FTS5 search hit joined with its meeting row.
public struct MeetingSearchHit: Equatable, Sendable {
    public let meeting: Meeting
    public let snippet: String?
    /// First turn whose text contains a query token (for scroll-to-highlight, REQ-014).
    public let matchedTurnID: String?
    public let matchedTurnText: String?

    public init(meeting: Meeting, snippet: String?, matchedTurnID: String?, matchedTurnText: String?) {
        self.meeting = meeting
        self.snippet = snippet
        self.matchedTurnID = matchedTurnID
        self.matchedTurnText = matchedTurnText
    }
}
