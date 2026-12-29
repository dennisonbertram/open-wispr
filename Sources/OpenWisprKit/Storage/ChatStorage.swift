import Foundation
import GRDB

/// One question or answer. `meetingID` is nil on the Ask page.
public struct ChatMessage: Equatable, Identifiable, Sendable {
    public enum Role: String, Sendable {
        case question
        case answer
    }

    public var id: String
    public var meetingID: String?
    public var role: Role
    public var text: String
    /// The passages an answer cites, in the order of its numbers.
    public var sources: [Passage]
    /// The meetings whose words the model was given for an answer. Deleting one of them deletes it.
    public var meetingIDs: [String]
    public var createdAt: Int64

    public init(id: String = UUID().uuidString, meetingID: String? = nil, role: Role, text: String,
                sources: [Passage] = [], meetingIDs: [String] = [], createdAt: Int64 = EpochClock.nowMs()) {
        self.id = id
        self.meetingID = meetingID
        self.role = role
        self.text = text
        self.sources = sources
        self.meetingIDs = meetingIDs
        self.createdAt = createdAt
    }
}

public extension DatabaseManager {
    /// One conversation, oldest first.
    func chatMessages(meetingID: String?) throws -> [ChatMessage] {
        try dbPool.read { db in
            // `IS` also matches NULL. Equal times keep the order they were written in.
            try Row.fetchAll(db, sql: "SELECT * FROM chat_messages WHERE meeting_id IS ? ORDER BY created_at, rowid", arguments: [meetingID]).map { row in
                let json: String? = row["sources_json"]
                let meetings: String? = row["meeting_ids"]
                return ChatMessage(
                    id: row["id"], meetingID: row["meeting_id"], role: ChatMessage.Role(rawValue: row["role"]) ?? .answer,
                    text: row["text"],
                    sources: json.flatMap { try? JSONDecoder().decode([Passage].self, from: Data($0.utf8)) } ?? [],
                    meetingIDs: meetings.flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? [],
                    createdAt: row["created_at"]
                )
            }
        }
    }

    func appendChatMessage(_ message: ChatMessage) throws {
        let json = message.sources.isEmpty ? nil : String(data: try JSONEncoder().encode(message.sources), encoding: .utf8)
        let meetings = message.meetingIDs.isEmpty ? nil : String(data: try JSONEncoder().encode(message.meetingIDs), encoding: .utf8)
        try dbPool.write { db in
            try db.execute(
                sql: "INSERT INTO chat_messages (id, meeting_id, role, text, sources_json, meeting_ids, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
                arguments: [message.id, message.meetingID, message.role.rawValue, message.text, json, meetings, message.createdAt]
            )
        }
    }

    func deleteConversation(meetingID: String?) throws {
        try dbPool.write { try $0.execute(sql: "DELETE FROM chat_messages WHERE meeting_id IS ?", arguments: [meetingID]) }
    }
}
