import Foundation
import GRDB

public enum StorageError: Error, Equatable, Sendable {
    case invalidDictionaryEntry(DictionaryValidationError)
    case meetingNotFound(String)
}

// MARK: - Meetings

public extension DatabaseManager {
    @discardableResult
    func insertMeeting(_ meeting: Meeting) throws -> Meeting {
        try dbPool.write { db in
            var copy = meeting
            try copy.insert(db)
            return copy
        }
    }

    func updateMeeting(_ meeting: Meeting) throws {
        try dbPool.write { db in
            try meeting.update(db)
        }
    }

    func saveMeeting(_ meeting: Meeting) throws {
        try dbPool.write { db in
            var copy = meeting
            try copy.save(db)
        }
    }

    func meeting(id: String) throws -> Meeting? {
        try dbPool.read { db in
            try Meeting.fetchOne(db, key: id)
        }
    }

    /// A meeting and its transcript as they were at one moment.
    func meetingWithTurns(id: String) throws -> (meeting: Meeting, turns: [Turn])? {
        try dbPool.read { db in
            guard let meeting = try Meeting.fetchOne(db, key: id) else { return nil }
            let turns = try Turn.fetchAll(db, sql: "SELECT * FROM turns WHERE meeting_id = ? ORDER BY start_ms ASC, id ASC", arguments: [id])
            return (meeting, turns)
        }
    }

    func allMeetings() throws -> [Meeting] {
        try dbPool.read { db in
            try Meeting.fetchAll(db, sql: "SELECT * FROM meetings ORDER BY started_at DESC, id ASC")
        }
    }

    func meetings(withStatus status: MeetingStatus) throws -> [Meeting] {
        try dbPool.read { db in
            try Meeting.fetchAll(
                db,
                sql: "SELECT * FROM meetings WHERE status = ? ORDER BY started_at DESC",
                arguments: [status.rawValue]
            )
        }
    }

    /// Meetings left in `recording` / `interrupted` from a crash, kill, or sleep (REQ-018 / REQ-009).
    func orphanedMeetings() throws -> [Meeting] {
        try dbPool.read { db in
            try Meeting.fetchAll(
                db,
                sql: """
                SELECT * FROM meetings
                WHERE status IN ('recording', 'interrupted')
                ORDER BY started_at DESC
                """
            )
        }
    }

    func setMeetingStatus(id: String, status: MeetingStatus, endedAt: Int64? = nil) throws {
        try dbPool.write { db in
            if let endedAt {
                try db.execute(
                    sql: "UPDATE meetings SET status = ?, ended_at = ? WHERE id = ?",
                    arguments: [status.rawValue, endedAt, id]
                )
            } else {
                try db.execute(
                    sql: "UPDATE meetings SET status = ? WHERE id = ?",
                    arguments: [status.rawValue, id]
                )
            }
        }
    }

    func setRoomDiarize(meetingID: String, enabled: Bool) throws {
        try dbPool.write { db in
            try db.execute(
                sql: "UPDATE meetings SET room_diarize = ? WHERE id = ?",
                arguments: [enabled, meetingID]
            )
        }
    }

    func setSummary(meetingID: String, summary: MeetingSummary, source: SummarySource) throws {
        let encoder = JSONEncoder()
        let json = String(data: try encoder.encode(summary), encoding: .utf8) ?? "{}"
        try dbPool.write { db in
            try db.execute(
                sql: """
                UPDATE meetings SET summary_json = ?, summary_text = ?, summary_source = ? WHERE id = ?
                """,
                arguments: [json, summary.flattenedText, source.rawValue, meetingID]
            )
        }
    }

    func markAudioDeleted(meetingID: String, at timestamp: Int64 = EpochClock.nowMs()) throws {
        try dbPool.write { db in
            try db.execute(
                sql: "UPDATE meetings SET audio_deleted_at = ? WHERE id = ?",
                arguments: [timestamp, meetingID]
            )
        }
    }

    /// Permanently deletes a meeting (cascading `turns` and the `meetings_fts` row)
    /// and removes its raw audio directory when present (REQ-013).
    func deleteMeeting(id: String, audioRootDirectory: URL? = nil) throws {
        let meeting = try meeting(id: id)
        try dbPool.write { db in
            // An answer can repeat anything the model was given, so it goes with each of those meetings,
            // and its question with it.
            let used = "EXISTS (SELECT 1 FROM json_each(a.meeting_ids) WHERE value = ?)"
            try db.execute(sql: """
            DELETE FROM chat_messages WHERE rowid IN (
                SELECT (SELECT MAX(q.rowid) FROM chat_messages q WHERE q.meeting_id IS a.meeting_id AND q.role = 'question' AND q.rowid < a.rowid)
                FROM chat_messages a WHERE \(used)
            )
            """, arguments: [id])
            try db.execute(sql: "DELETE FROM chat_messages AS a WHERE \(used)", arguments: [id])
            try db.execute(sql: "DELETE FROM meetings WHERE id = ?", arguments: [id])
            // Last, and inside the transaction: if the audio can't be removed, or the app dies here,
            // the meeting stays listed and can be deleted again.
            let directory = audioRootDirectory.flatMap { meeting?.audioDirectory(in: $0) }
                ?? meeting?.audioDir.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            if let directory, FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        }
    }

    /// Renames a remote speaker's turns **within the current meeting only** (D-07 / REQ-011).
    /// Older meetings are never rewritten. Returns the number of turns updated.
    @discardableResult
    func renameSpeaker(meetingID: String, from oldName: String, to newName: String) throws -> Int {
        try changeTurns(meetingID: meetingID) { db in
            try db.execute(
                sql: """
                UPDATE turns SET speaker_name = ?
                WHERE meeting_id = ? AND speaker_name = ?
                """,
                arguments: [newName, meetingID, oldName]
            )
            return db.changesCount
        }
    }

    /// Merges `sourceName` into `targetName` within the current meeting only.
    @discardableResult
    func mergeSpeakers(meetingID: String, source: String, into target: String) throws -> Int {
        try renameSpeaker(meetingID: meetingID, from: source, to: target)
    }

    /// Every distinct remote speaker label in a meeting, ordered by first appearance.
    func remoteSpeakerNames(meetingID: String) throws -> [String] {
        try dbPool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT speaker_name, MIN(start_ms) AS first_ms
                FROM turns
                WHERE meeting_id = ? AND channel = 'remote'
                GROUP BY speaker_name
                ORDER BY first_ms ASC
                """,
                arguments: [meetingID]
            )
            return rows.map { $0["speaker_name"] as String }
        }
    }
}

// MARK: - Turns

extension DatabaseManager {
    /// Changes many turns of one meeting. Its search entry holds the whole transcript, and the triggers
    /// write it again for every turn, which takes seconds in a long meeting. Here it is written once.
    func changeTurns<T>(meetingID: String, _ change: (Database) throws -> T) throws -> T {
        try dbPool.write { db in
            for name in ["turns_ai", "turns_au", "turns_ad"] { try db.execute(sql: "DROP TRIGGER IF EXISTS \(name)") }
            let result = try change(db)
            try db.execute(sql: SchemaV1.rebuildFTSRowSQL(meetingIDExpression: ":id"), arguments: ["id": meetingID])
            // The transaction brings them back if anything fails before this.
            for sql in SchemaV1.triggerStatements { try db.execute(sql: sql) }
            return result
        }
    }
}

public extension DatabaseManager {
    func insertTurn(_ turn: Turn) throws {
        try dbPool.write { db in
            var copy = turn
            try copy.insert(db)
        }
    }

    func insertTurns(_ turns: [Turn]) throws {
        guard !turns.isEmpty else { return }
        try dbPool.write { db in
            for var turn in turns {
                try turn.insert(db)
            }
        }
    }

    func updateTurn(_ turn: Turn) throws {
        try dbPool.write { db in
            try turn.update(db)
        }
    }

    /// A live draft arrives late, so it only fills a turn that still has no text. Returns true if it did.
    func setDraftText(turnID: String, text: String) throws -> Bool {
        try dbPool.write { db in
            try db.execute(sql: "UPDATE turns SET text = ? WHERE id = ? AND text = ''", arguments: [text, turnID])
            return db.changesCount > 0
        }
    }

    func turns(meetingID: String) throws -> [Turn] {
        try dbPool.read { db in
            try Turn.fetchAll(
                db,
                sql: "SELECT * FROM turns WHERE meeting_id = ? ORDER BY start_ms ASC, id ASC",
                arguments: [meetingID]
            )
        }
    }

    /// Replaces all turns for a meeting atomically (used after post-meeting diarization).
    func replaceTurns(meetingID: String, with newTurns: [Turn]) throws {
        try changeTurns(meetingID: meetingID) { db in
            try db.execute(sql: "DELETE FROM turns WHERE meeting_id = ?", arguments: [meetingID])
            for turn in newTurns {
                var copy = Turn(
                    id: turn.id,
                    meetingID: meetingID,
                    channel: turn.channelValue,
                    clusterID: turn.clusterID,
                    speakerName: turn.speakerName,
                    voiceprintID: turn.voiceprintID,
                    matchConfidence: turn.matchConfidence,
                    startMs: turn.startMs,
                    endMs: turn.endMs,
                    text: turn.text
                )
                try copy.insert(db)
            }
        }
    }
}

// MARK: - FTS5 Search

public extension DatabaseManager {
    /// Searches `meetings_fts` (title, summary, speaker names, transcript) with
    /// user tokens safely quoted. Optional platform filter chips combine with search.
    func searchMeetings(
        query: String,
        platform: MeetingPlatform? = nil,
        limit: Int = 50
    ) throws -> [MeetingSearchHit] {
        guard let expression = FTS5Query.sanitizedMatchExpression(query) else { return [] }
        let hits: [(Meeting, String?)] = try dbPool.read { db in
            var sql = """
                SELECT m.*, snippet(meetings_fts, 4, '<mark>', '</mark>', '…', 12) AS fts_snippet
                FROM meetings_fts
                JOIN meetings m ON m.id = meetings_fts.meeting_id
                WHERE meetings_fts MATCH ?
                """
            var arguments: [any DatabaseValueConvertible] = [expression]
            if let platform {
                sql += " AND m.platform = ?"
                arguments.append(platform.rawValue)
            }
            sql += " ORDER BY bm25(meetings_fts), m.started_at DESC LIMIT ?"
            arguments.append(limit)
            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
            return try rows.map { row in
                let meeting = try Meeting(row: row)
                let snippet: String? = row["fts_snippet"]
                return (meeting, snippet)
            }
        }

        let tokens = FTS5Query.highlightTokens(query)
        var results: [MeetingSearchHit] = []
        results.reserveCapacity(hits.count)
        for (meeting, snippet) in hits {
            let meetingTurns = (try? turns(meetingID: meeting.id)) ?? []
            var matchedTurn: Turn?
            if !tokens.isEmpty {
                matchedTurn = meetingTurns.first { turn in
                    let text = turn.text.lowercased()
                    let speaker = turn.speakerName.lowercased()
                    return tokens.contains { text.contains($0) || speaker.contains($0) }
                }
            }
            results.append(
                MeetingSearchHit(
                    meeting: meeting,
                    snippet: snippet,
                    matchedTurnID: matchedTurn?.id,
                    matchedTurnText: matchedTurn?.text
                )
            )
        }
        return results
    }

    /// Rebuilds both search indexes from `meetings` + `turns` (repair helper).
    func rebuildFTSIndex() throws {
        try dbPool.write { db in
            try db.execute(sql: "INSERT INTO turns_fts(turns_fts) VALUES ('rebuild')")
            try db.execute(sql: "DELETE FROM meetings_fts")
            try db.execute(
                sql: """
                INSERT INTO meetings_fts(meeting_id, title, summary_text, speaker_names, transcript_text)
                SELECT
                    m.id,
                    m.title,
                    COALESCE(m.summary_text, ''),
                    COALESCE((
                        SELECT group_concat(speaker_name, ' ')
                        FROM (SELECT DISTINCT speaker_name FROM turns WHERE meeting_id = m.id ORDER BY speaker_name)
                    ), ''),
                    COALESCE((
                        SELECT group_concat(text, ' ')
                        FROM (SELECT text FROM turns WHERE meeting_id = m.id ORDER BY start_ms, id)
                    ), '')
                FROM meetings m
                """
            )
        }
    }
}

// MARK: - Dictionary

public extension DatabaseManager {
    /// Validates and inserts (or refreshes) a dictionary entry. Returns the persisted row.
    @discardableResult
    func addDictionaryEntry(
        misspelling: String,
        replacement: String,
        now: Int64 = EpochClock.nowMs()
    ) throws -> DictionaryEntry {
        let validated: DictionaryValidator.ValidatedEntry
        do {
            validated = try DictionaryValidator.validate(misspelling: misspelling, replacement: replacement)
        } catch let error as DictionaryValidationError {
            throw StorageError.invalidDictionaryEntry(error)
        }
        return try dbPool.write { db in
            if let existing = try DictionaryEntry.fetchOne(
                db,
                sql: """
                SELECT * FROM dictionary_entries
                WHERE lower(misspelling) = lower(?) AND lower(replacement) = lower(?)
                """,
                arguments: [validated.misspelling, validated.replacement]
            ) {
                var updated = existing
                updated.misspelling = validated.misspelling
                updated.replacement = validated.replacement
                updated.updatedAt = now
                try updated.update(db)
                return updated
            }
            var entry = DictionaryEntry(
                misspelling: validated.misspelling,
                replacement: validated.replacement,
                updatedAt: now
            )
            try entry.insert(db)
            return entry
        }
    }

    func dictionaryEntries() throws -> [DictionaryEntry] {
        try dbPool.read { db in
            try DictionaryEntry.fetchAll(
                db,
                sql: "SELECT * FROM dictionary_entries ORDER BY updated_at DESC, id ASC"
            )
        }
    }

    /// Active inference query: `ORDER BY updated_at DESC LIMIT 200` (architecture.md §3).
    func activeDictionaryEntries(limit: Int = 200) throws -> [DictionaryEntry] {
        try dbPool.read { db in
            try DictionaryEntry.fetchAll(
                db,
                sql: "SELECT * FROM dictionary_entries ORDER BY updated_at DESC, id DESC LIMIT ?",
                arguments: [limit]
            )
        }
    }

    func deleteDictionaryEntry(id: String) throws {
        try dbPool.write { db in
            try db.execute(sql: "DELETE FROM dictionary_entries WHERE id = ?", arguments: [id])
        }
    }
}

// MARK: - Dictation history

public extension DatabaseManager {
    func insertDictation(_ dictation: Dictation) throws {
        try dbPool.write { db in try dictation.insert(db) }
    }

    func markDictationInserted(id: String) throws {
        try dbPool.write { db in
            try db.execute(sql: "UPDATE dictations SET was_inserted = 1 WHERE id = ?", arguments: [id])
        }
    }

    func dictations() throws -> [Dictation] {
        try dbPool.read { db in
            try Dictation.fetchAll(db, sql: "SELECT * FROM dictations ORDER BY created_at DESC, rowid DESC")
        }
    }

    func deleteDictation(id: String) throws {
        _ = try dbPool.write { db in try Dictation.deleteOne(db, key: id) }
    }

    func deleteAllDictations() throws {
        _ = try dbPool.write { db in try Dictation.deleteAll(db) }
    }
}

// MARK: - Voiceprints

public extension DatabaseManager {
    func saveVoiceprint(_ voiceprint: Voiceprint) throws {
        try dbPool.write { db in
            var copy = voiceprint
            try copy.save(db)
        }
    }

    func voiceprints() throws -> [Voiceprint] {
        try dbPool.read { db in
            try Voiceprint.fetchAll(db, sql: "SELECT * FROM voiceprints ORDER BY display_name ASC")
        }
    }

    func voiceprint(id: String) throws -> Voiceprint? {
        try dbPool.read { db in
            try Voiceprint.fetchOne(db, key: id)
        }
    }

    func deleteVoiceprint(id: String) throws {
        try dbPool.write { db in
            try db.execute(sql: "DELETE FROM voiceprints WHERE id = ?", arguments: [id])
        }
    }

    func deleteAllVoiceprints() throws {
        try dbPool.write { db in
            try db.execute(sql: "DELETE FROM voiceprints")
        }
    }
}

// MARK: - Ignored Apps

public extension DatabaseManager {
    func ignoreApp(bundleID: String, now: Int64 = EpochClock.nowMs()) throws {
        try dbPool.write { db in
            try db.execute(
                sql: "INSERT OR IGNORE INTO ignored_apps(bundle_id, created_at) VALUES (?, ?)",
                arguments: [bundleID, now]
            )
        }
    }

    func unignoreApp(bundleID: String) throws {
        try dbPool.write { db in
            try db.execute(sql: "DELETE FROM ignored_apps WHERE bundle_id = ?", arguments: [bundleID])
        }
    }

    func isAppIgnored(bundleID: String) throws -> Bool {
        try dbPool.read { db in
            let count = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM ignored_apps WHERE bundle_id = ?",
                arguments: [bundleID]
            ) ?? 0
            return count > 0
        }
    }

    func ignoredApps() throws -> [IgnoredApp] {
        try dbPool.read { db in
            try IgnoredApp.fetchAll(db, sql: "SELECT * FROM ignored_apps ORDER BY created_at DESC")
        }
    }
}

// MARK: - Bulk wipe

public extension DatabaseManager {
    func saveVoiceLevels(_ levels: VoiceLevels, meetingID: String) throws {
        try dbPool.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO meeting_levels (meeting_id, you, remote) VALUES (?, ?, ?)",
                arguments: [meetingID, Data(levels.you), Data(levels.remote)]
            )
        }
    }

    func voiceLevels(meetingID: String) throws -> VoiceLevels? {
        try dbPool.read { db in
            try Row.fetchOne(db, sql: "SELECT you, remote FROM meeting_levels WHERE meeting_id = ?", arguments: [meetingID])
                .map { VoiceLevels(you: [UInt8]($0["you"] as Data), remote: [UInt8]($0["remote"] as Data)) }
        }
    }

    /// Finished meetings that still have audio but were never measured.
    func meetingIDsWithoutVoiceLevels() throws -> [String] {
        try dbPool.read { db in
            try String.fetchAll(db, sql: """
            SELECT id FROM meetings
            WHERE status = 'completed' AND audio_dir IS NOT NULL AND audio_deleted_at IS NULL
              AND id NOT IN (SELECT meeting_id FROM meeting_levels)
            """)
        }
    }

    func voiceMap(meetingID: String) throws -> VoiceMap {
        VoiceMap(turns: try turns(meetingID: meetingID), levels: try voiceLevels(meetingID: meetingID))
    }
}

public extension DatabaseManager {
    /// Removes every row from user-content tables (used by Uninstall / Wipe All Data).
    func wipeAllContent() throws {
        try dbPool.write { db in
            try db.execute(sql: "DELETE FROM chat_messages")
            try db.execute(sql: "DELETE FROM meeting_levels")
            try db.execute(sql: "DELETE FROM meetings")
            try db.execute(sql: "DELETE FROM turns")
            try db.execute(sql: "DELETE FROM voiceprints")
            try db.execute(sql: "DELETE FROM dictionary_entries")
            try db.execute(sql: "DELETE FROM ignored_apps")
            try db.execute(sql: "DELETE FROM dictations")
            try db.execute(sql: "DELETE FROM meetings_fts")
        }
    }
}
