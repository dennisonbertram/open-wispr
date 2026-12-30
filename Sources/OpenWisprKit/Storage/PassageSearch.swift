import Foundation
import GRDB

/// Something that was said, with who said it, when, and in which meeting.
public struct Passage: Codable, Equatable, Sendable, Identifiable {
    public var meetingID: String
    public var meetingTitle: String
    /// When the meeting started, in milliseconds since 1970.
    public var meetingStartedAt: Int64
    public var turnID: String
    public var speaker: String
    public var startMs: Int64
    public var endMs: Int64
    public var text: String

    public var id: String { turnID }

    /// The row of a transcript that holds this passage. A transcript that was rebuilt has new rows,
    /// so it falls back to the one being spoken at that time.
    public func row(in turns: [Turn]) -> String? {
        turns.contains { $0.id == turnID } ? turnID : (turns.last { $0.startMs <= startMs } ?? turns.first)?.id
    }
}

public extension DatabaseManager {
    /// The passages that fit `question` best, best first. Any of its words may match, in any form ("decided", "decide").
    /// Empty when the question has no word worth searching for, or when nothing matches.
    func searchPassages(
        _ question: String,
        meetingID: String? = nil,
        from: Int64? = nil,
        to: Int64? = nil,
        limit: Int = 12
    ) throws -> [Passage] {
        let words = Self.searchWords(in: question)
        guard !words.isEmpty, limit > 0 else { return [] }
        var filters = "", arguments: [any DatabaseValueConvertible] = [words.map { "\"\($0)\"" }.joined(separator: " OR ")]
        if let meetingID { filters += " AND t.meeting_id = ?"; arguments.append(meetingID) }
        if let from { filters += " AND m.started_at >= ?"; arguments.append(from) }
        if let to { filters += " AND m.started_at < ?"; arguments.append(to) }
        arguments.append(limit)
        let rest = """
            JOIN turns_fts f ON f.rowid = t.rowid
            WHERE turns_fts MATCH ?\(filters)
            ORDER BY bm25(turns_fts, 0.5, 1.0), m.started_at DESC, t.start_ms LIMIT ?
            """
        return try dbPool.read { [arguments] db in try Self.passages(db, rest, arguments) }
    }

    /// The passage with up to `count` others before and after it, in the order they were spoken.
    func passages(around turnID: String, count: Int = 2) throws -> [Passage] {
        // A negative LIMIT would mean every row.
        let count = max(0, count)
        // One transaction, so that a transcript being replaced is never seen half and half.
        return try dbPool.read { db in
            guard let center = try Self.passages(db, "WHERE t.id = ?", [turnID]).first else { return [] }
            let before = try Self.passages(
                db,
                "WHERE t.meeting_id = ? AND (t.start_ms, t.id) < (?, ?) ORDER BY t.start_ms DESC, t.id DESC LIMIT ?",
                [center.meetingID, center.startMs, center.turnID, count]
            )
            let after = try Self.passages(
                db,
                "WHERE t.meeting_id = ? AND (t.start_ms, t.id) > (?, ?) ORDER BY t.start_ms, t.id LIMIT ?",
                [center.meetingID, center.startMs, center.turnID, count]
            )
            return before.reversed() + [center] + after
        }
    }

    private static func passages(_ db: Database, _ rest: String, _ arguments: [any DatabaseValueConvertible]) throws -> [Passage] {
        try Row.fetchAll(db, sql: """
        SELECT t.id, t.meeting_id, m.title, m.started_at, t.speaker_name, t.start_ms, t.end_ms, t.text
        FROM turns t JOIN meetings m ON m.id = t.meeting_id
        \(rest)
        """, arguments: StatementArguments(arguments)).map {
            Passage(meetingID: $0["meeting_id"], meetingTitle: $0["title"], meetingStartedAt: $0["started_at"], turnID: $0["id"],
                    speaker: $0["speaker_name"], startMs: $0["start_ms"], endMs: $0["end_ms"], text: $0["text"])
        }
    }

    /// The words of a question that say what it is about. Only letters and digits, so they are safe in a search expression.
    static func searchWords(in question: String) -> [String] {
        let words = question.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "'s\\b", with: "", options: .regularExpression)
            .split { !($0.isLetter || $0.isNumber || $0 == "'") }
            .filter { !emptyWords.contains(String($0)) }
            .flatMap { $0.split(separator: "'") }
            // A quote mark can hide inside a letter: some scripts have marks that join what follows.
            .map { String(String.UnicodeScalarView($0.unicodeScalars.filter { $0 != "\"" })) }
        var seen = Set<String>()
        return Array(words.filter { seen.insert($0).inserted }.prefix(24))
    }

    private static let emptyWords: Set<String> = Set("""
    a an and are as at be been but by can could did do does for from had has have he her him his how i i'm in is it its me my \
    of on or our she should so some that the their them then there they this to us was we were what when where which who whom \
    why will with would you your about any anything did didn't don't meeting meetings notes said say says talk talked tell
    """.split(separator: " ").map(String.init))
}
