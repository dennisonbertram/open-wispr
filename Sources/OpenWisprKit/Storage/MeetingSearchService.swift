import Foundation

/// Result set used by the `VIEW-04` `⌘K` search bar + platform filter chips.
public struct MeetingSearchResultSet: Equatable, Sendable {
    public let hits: [MeetingSearchHit]
    public let query: String
    public let platform: MeetingPlatform?

    public init(hits: [MeetingSearchHit], query: String, platform: MeetingPlatform?) {
        self.hits = hits
        self.query = query
        self.platform = platform
    }

    public var meetings: [Meeting] {
        hits.map(\.meeting)
    }

    public var meetingIDs: [String] {
        hits.map(\.meeting.id)
    }

    public func matchedTurnID(for meetingID: String) -> String? {
        hits.first { $0.meeting.id == meetingID }?.matchedTurnID
    }

    public func matchedTurnText(for meetingID: String) -> String? {
        hits.first { $0.meeting.id == meetingID }?.matchedTurnText
    }
}

/// Wraps SQLite FTS5 search + platform filtering for the Meetings workspace.
public final class MeetingSearchService: Sendable {
    public let database: DatabaseManager

    public init(database: DatabaseManager) {
        self.database = database
    }

    /// Empty query lists all meetings, newest first, filtered by platform chip; a
    /// non-empty query runs FTS5 (`< 50 ms`) with the platform chip combined.
    public func search(query: String, platform: MeetingPlatform? = nil, limit: Int? = nil) throws -> MeetingSearchResultSet {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let meetings = try database.allMeetings().filter { meeting in
                guard let platform else { return true }
                return meeting.platformValue == platform
            }
            let hits = meetings.prefix(limit ?? .max).map { MeetingSearchHit(meeting: $0, snippet: nil, matchedTurnID: nil, matchedTurnText: nil) }
            return MeetingSearchResultSet(hits: Array(hits), query: trimmed, platform: platform)
        }
        let hits = try database.searchMeetings(query: trimmed, platform: platform, limit: limit ?? 50)
        return MeetingSearchResultSet(hits: hits, query: trimmed, platform: platform)
    }

    /// Search hits for a non-empty query without limit trimming concerns.
    public func searchHits(query: String, platform: MeetingPlatform? = nil) throws -> [MeetingSearchHit] {
        try search(query: query, platform: platform).hits
    }
}
