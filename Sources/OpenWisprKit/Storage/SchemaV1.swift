import Foundation
import GRDB

/// A single versioned schema migration. `version` maps to `PRAGMA user_version`
/// and the pre-migration backup suffix `.bak-<oldSchemaVersion>`.
public struct SchemaMigration: Sendable {
    public let version: Int
    public let name: String
    public let migrate: @Sendable (Database) throws -> Void

    public init(version: Int, name: String, migrate: @escaping @Sendable (Database) throws -> Void) {
        self.version = version
        self.name = name
        self.migrate = migrate
    }
}

/// Schema v1 (architecture.md §3).
///
/// Tables: `meetings`, `turns`, `voiceprints`, `dictionary_entries`, `ignored_apps`,
/// plus the `meetings_fts` FTS5 virtual table kept in sync by triggers.
public enum SchemaV1 {
    public static let version = 1

    public static func migrate(_ db: Database) throws {
        for statement in tableStatements {
            try db.execute(sql: statement)
        }
        for statement in indexStatements {
            try db.execute(sql: statement)
        }
        for statement in triggerStatements {
            try db.execute(sql: statement)
        }
    }

    static let tableStatements: [String] = [
        """
        CREATE TABLE IF NOT EXISTS meetings (
            id TEXT PRIMARY KEY NOT NULL,
            title TEXT NOT NULL,
            platform TEXT NOT NULL,
            calendar_event_id TEXT,
            attendees_json TEXT,
            started_at INTEGER NOT NULL,
            ended_at INTEGER,
            status TEXT NOT NULL,
            room_diarize INTEGER NOT NULL DEFAULT 0,
            summary_json TEXT,
            summary_text TEXT,
            summary_source TEXT,
            audio_dir TEXT,
            audio_deleted_at INTEGER
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS voiceprints (
            id TEXT PRIMARY KEY NOT NULL,
            display_name TEXT NOT NULL,
            embedding BLOB NOT NULL,
            sample_count INTEGER NOT NULL DEFAULT 1,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS turns (
            id TEXT PRIMARY KEY NOT NULL,
            meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
            channel TEXT NOT NULL,
            cluster_id TEXT,
            speaker_name TEXT NOT NULL,
            voiceprint_id TEXT REFERENCES voiceprints(id) ON DELETE SET NULL,
            match_confidence REAL,
            start_ms INTEGER NOT NULL,
            end_ms INTEGER NOT NULL,
            text TEXT NOT NULL
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS dictionary_entries (
            id TEXT PRIMARY KEY NOT NULL,
            misspelling TEXT NOT NULL DEFAULT '' CHECK(length(misspelling) <= 60),
            replacement TEXT NOT NULL CHECK(length(replacement) BETWEEN 1 AND 60),
            updated_at INTEGER NOT NULL
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS ignored_apps (
            bundle_id TEXT PRIMARY KEY NOT NULL,
            created_at INTEGER NOT NULL
        )
        """,
        """
        CREATE VIRTUAL TABLE IF NOT EXISTS meetings_fts USING fts5(
            meeting_id UNINDEXED,
            title,
            summary_text,
            speaker_names,
            transcript_text,
            tokenize = 'unicode61'
        )
        """
    ]

    static let indexStatements: [String] = [
        "CREATE INDEX IF NOT EXISTS idx_meetings_started_at ON meetings(started_at DESC)",
        "CREATE INDEX IF NOT EXISTS idx_meetings_status ON meetings(status)",
        "CREATE INDEX IF NOT EXISTS idx_turns_meeting_start ON turns(meeting_id, start_ms)",
        """
        CREATE UNIQUE INDEX IF NOT EXISTS idx_dictionary_unique
        ON dictionary_entries(lower(misspelling), lower(replacement))
        """
    ]

    /// Rebuilds the FTS row for a meeting from `meetings` + aggregated `turns`.
    /// The `speaker_names` / `transcript_text` subqueries intentionally use
    /// deterministic ordering so snippets remain stable.
    private static func rebuildFTSRowSQL(meetingIDExpression: String) -> String {
        """
        DELETE FROM meetings_fts WHERE meeting_id = \(meetingIDExpression);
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
        WHERE m.id = \(meetingIDExpression);
        """
    }

    static let triggerStatements: [String] = [
        """
        CREATE TRIGGER IF NOT EXISTS meetings_ai AFTER INSERT ON meetings BEGIN
            \(rebuildFTSRowSQL(meetingIDExpression: "NEW.id"))
        END
        """,
        """
        CREATE TRIGGER IF NOT EXISTS meetings_au AFTER UPDATE ON meetings BEGIN
            \(rebuildFTSRowSQL(meetingIDExpression: "NEW.id"))
        END
        """,
        """
        CREATE TRIGGER IF NOT EXISTS meetings_ad AFTER DELETE ON meetings BEGIN
            DELETE FROM meetings_fts WHERE meeting_id = OLD.id;
        END
        """,
        """
        CREATE TRIGGER IF NOT EXISTS turns_ai AFTER INSERT ON turns BEGIN
            \(rebuildFTSRowSQL(meetingIDExpression: "NEW.meeting_id"))
        END
        """,
        """
        CREATE TRIGGER IF NOT EXISTS turns_au AFTER UPDATE ON turns BEGIN
            \(rebuildFTSRowSQL(meetingIDExpression: "NEW.meeting_id"))
            DELETE FROM meetings_fts WHERE meeting_id = OLD.meeting_id AND OLD.meeting_id <> NEW.meeting_id;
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
            WHERE m.id = OLD.meeting_id AND OLD.meeting_id <> NEW.meeting_id;
        END
        """,
        """
        CREATE TRIGGER IF NOT EXISTS turns_ad AFTER DELETE ON turns BEGIN
            \(rebuildFTSRowSQL(meetingIDExpression: "OLD.meeting_id"))
        END
        """
    ]
}

public enum SchemaMigrations {
    /// Latest schema version shipped by this build.
    public static let currentVersion = 5

    public static let all: [SchemaMigration] = [
        SchemaMigration(version: SchemaV1.version, name: "v1_initial") { db in
            try SchemaV1.migrate(db)
        },
        SchemaMigration(version: 2, name: "v2_dictation_history") { db in
            try db.execute(sql: """
            CREATE TABLE dictations (
                id TEXT PRIMARY KEY NOT NULL,
                text TEXT NOT NULL,
                created_at INTEGER NOT NULL
            )
            """)
        },
        SchemaMigration(version: 3, name: "v3_dictation_recovery") { db in
            // Older rows never recorded whether the text was inserted, so they are not flagged.
            try db.execute(sql: "ALTER TABLE dictations ADD COLUMN was_inserted INTEGER NOT NULL DEFAULT 1")
            try db.execute(sql: "ALTER TABLE dictations ADD COLUMN raw_text TEXT")
        },
        SchemaMigration(version: 4, name: "v4_meeting_levels") { db in
            // Separate from `meetings`, where every update rebuilds the search index.
            try db.execute(sql: """
            CREATE TABLE meeting_levels (
                meeting_id TEXT PRIMARY KEY NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
                you BLOB NOT NULL,
                remote BLOB NOT NULL
            )
            """)
        },
        SchemaMigration(version: 5, name: "v5_passages_and_chat") { db in
            // One entry for each spoken passage. The text itself stays in `turns`.
            // After a VACUUM, which can renumber `turns`, this index needs a 'rebuild'.
            try db.execute(sql: """
            CREATE VIRTUAL TABLE turns_fts USING fts5(
                speaker_name, text, content = 'turns', content_rowid = 'rowid', tokenize = 'porter unicode61'
            );
            CREATE TRIGGER turns_fts_ai AFTER INSERT ON turns BEGIN
                INSERT INTO turns_fts(rowid, speaker_name, text) VALUES (NEW.rowid, NEW.speaker_name, NEW.text);
            END;
            CREATE TRIGGER turns_fts_ad AFTER DELETE ON turns BEGIN
                INSERT INTO turns_fts(turns_fts, rowid, speaker_name, text) VALUES ('delete', OLD.rowid, OLD.speaker_name, OLD.text);
            END;
            CREATE TRIGGER turns_fts_au AFTER UPDATE ON turns BEGIN
                INSERT INTO turns_fts(turns_fts, rowid, speaker_name, text) VALUES ('delete', OLD.rowid, OLD.speaker_name, OLD.text);
                INSERT INTO turns_fts(rowid, speaker_name, text) VALUES (NEW.rowid, NEW.speaker_name, NEW.text);
            END;
            INSERT INTO turns_fts(turns_fts) VALUES ('rebuild');
            """)
            // Questions and answers. Without a meeting they belong to the Ask page.
            try db.execute(sql: """
            CREATE TABLE chat_messages (
                id TEXT PRIMARY KEY NOT NULL,
                meeting_id TEXT REFERENCES meetings(id) ON DELETE CASCADE,
                role TEXT NOT NULL CHECK(role IN ('question', 'answer')),
                text TEXT NOT NULL,
                sources_json TEXT,
                meeting_ids TEXT,
                created_at INTEGER NOT NULL
            );
            CREATE INDEX idx_chat_messages ON chat_messages(meeting_id, created_at);
            """)
        }
    ]
}
