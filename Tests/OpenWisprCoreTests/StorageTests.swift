import XCTest
import GRDB
@testable import OpenWisprCore

final class StorageTests: XCTestCase {
    private var tempDirectories: [URL] = []

    override func tearDown() {
        super.tearDown()
        for url in tempDirectories {
            try? FileManager.default.removeItem(at: url)
        }
        tempDirectories.removeAll()
    }

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("openwispr-storage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        tempDirectories.append(url)
        return url
    }

    private func makeManager(migrations: [SchemaMigration] = SchemaMigrations.all) throws -> DatabaseManager {
        let dir = try makeTempDirectory()
        return try DatabaseManager(url: dir.appendingPathComponent("openwispr.sqlite"), migrations: migrations)
    }

    // MARK: - WAL + round-trip

    func testDatabaseUsesWALAndForeignKeys() throws {
        let manager = try makeManager()
        XCTAssertEqual(try manager.journalMode().lowercased(), "wal")
        XCTAssertTrue(try manager.foreignKeysEnabled())
        XCTAssertEqual(manager.appliedSchemaVersion, SchemaMigrations.currentVersion)
        XCTAssertEqual(manager.databaseURL.lastPathComponent, "openwispr.sqlite")
        try manager.close()
    }

    func testMeetingAndTurnsRoundTrip() throws {
        let manager = try makeManager()
        var meeting = Meeting(
            id: "m-1",
            title: "Sprint planning",
            platform: .zoom,
            startedAt: 1_700_000_000_000,
            endedAt: 1_700_001_800_000,
            status: .completed
        )
        meeting = try manager.insertMeeting(meeting)
        try manager.insertTurn(Turn(id: "t-1", meetingID: "m-1", channel: .you, speakerName: "You", startMs: 0, endMs: 1500, text: "Hello everyone"))
        try manager.insertTurn(Turn(id: "t-2", meetingID: "m-1", channel: .remote, clusterID: "c1", speakerName: "Speaker 1", startMs: 1500, endMs: 3200, text: "Let's ship CoreAudio tomorrow"))

        let fetched = try XCTUnwrap(try manager.meeting(id: "m-1"))
        XCTAssertEqual(fetched.title, "Sprint planning")
        XCTAssertEqual(fetched.platformValue, .zoom)
        XCTAssertEqual(fetched.statusValue, .completed)
        XCTAssertEqual(fetched.durationMs, 1_800_000)
        XCTAssertEqual(fetched.startedAt, 1_700_000_000_000)

        let turns = try manager.turns(meetingID: "m-1")
        XCTAssertEqual(turns.map(\.id), ["t-1", "t-2"])
        XCTAssertEqual(turns[1].channelValue, .remote)
        XCTAssertEqual(turns[1].clusterID, "c1")
        try manager.close()
    }

    func testCascadeDeleteRemovesTurns() throws {
        let manager = try makeManager()
        _ = try manager.insertMeeting(Meeting(id: "m-1", title: "One", platform: .manual, startedAt: 1))
        try manager.insertTurn(Turn(id: "t-1", meetingID: "m-1", channel: .you, speakerName: "You", startMs: 0, endMs: 10, text: "hello"))
        try manager.deleteMeeting(id: "m-1")
        XCTAssertNil(try manager.meeting(id: "m-1"))
        XCTAssertTrue(try manager.turns(meetingID: "m-1").isEmpty)
        let count = try manager.dbPool.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM turns") ?? -1 }
        XCTAssertEqual(count, 0)
        try manager.close()
    }

    // MARK: - FTS5

    func testFTS5RoundTripAndTriggers() throws {
        let manager = try makeManager()
        _ = try manager.insertMeeting(Meeting(id: "m-1", title: "Design review", platform: .googleMeet, startedAt: 100))
        _ = try manager.insertMeeting(Meeting(id: "m-2", title: "Weekly sync", platform: .zoom, startedAt: 200))
        try manager.insertTurn(Turn(id: "t-1", meetingID: "m-1", channel: .remote, speakerName: "Priya Patel", startMs: 0, endMs: 900, text: "Let's ship CoreAudio tomorrow"))
        try manager.insertTurn(Turn(id: "t-2", meetingID: "m-2", channel: .you, speakerName: "You", startMs: 0, endMs: 900, text: "Budget looks fine"))

        // Search transcript content
        let transcriptHits = try manager.searchMeetings(query: "CoreAudio")
        XCTAssertEqual(transcriptHits.map(\.meeting.id), ["m-1"])
        XCTAssertEqual(transcriptHits.first?.matchedTurnID, "t-1")
        XCTAssertNotNil(transcriptHits.first?.matchedTurnText)

        // Search speaker names
        let speakerHits = try manager.searchMeetings(query: "Priya")
        XCTAssertEqual(speakerHits.map(\.meeting.id), ["m-1"])

        // Search titles
        let titleHits = try manager.searchMeetings(query: "Weekly")
        XCTAssertEqual(titleHits.map(\.meeting.id), ["m-2"])

        // Platform filter combines with search
        XCTAssertTrue(try manager.searchMeetings(query: "CoreAudio", platform: .zoom).isEmpty)
        XCTAssertEqual(try manager.searchMeetings(query: "CoreAudio", platform: .googleMeet).count, 1)

        // Updating a turn re-indexes via trigger
        var turn = try XCTUnwrap(try manager.turns(meetingID: "m-1").first)
        turn.text = "Let's ship ReleaseCandidate tomorrow"
        try manager.updateTurn(turn)
        XCTAssertTrue(try manager.searchMeetings(query: "CoreAudio").isEmpty)
        XCTAssertEqual(try manager.searchMeetings(query: "ReleaseCandidate").map(\.meeting.id), ["m-1"])

        // Updating summary re-indexes via meetings trigger and preserves transcript text
        try manager.setSummary(meetingID: "m-1", summary: MeetingSummary(topics: ["Kernel panic"], decisions: [], actions: ["Ship ReleaseCandidate"]), source: .localQwen)
        XCTAssertEqual(try manager.searchMeetings(query: "Kernel").map(\.meeting.id), ["m-1"])
        XCTAssertEqual(try manager.searchMeetings(query: "ReleaseCandidate").map(\.meeting.id), ["m-1"])

        // Deleting a turn removes its text from the index
        try manager.replaceTurns(meetingID: "m-2", with: [])
        XCTAssertTrue(try manager.searchMeetings(query: "Budget").isEmpty)

        // Deleting a meeting removes its FTS row
        try manager.deleteMeeting(id: "m-1")
        XCTAssertTrue(try manager.searchMeetings(query: "Kernel").isEmpty)
        XCTAssertTrue(try manager.searchMeetings(query: "Priya").isEmpty)

        try manager.close()
    }

    func testFTS5SanitizesSyntaxOperators() throws {
        let manager = try makeManager()
        _ = try manager.insertMeeting(Meeting(id: "m-1", title: "C++ and OR notes", platform: .manual, startedAt: 1))
        try manager.insertTurn(Turn(id: "t-1", meetingID: "m-1", channel: .you, speakerName: "You", startMs: 0, endMs: 100, text: "We discussed C++ runtime and error-handling"))

        // None of these must throw FTS5 syntax errors.
        for raw in ["C++", "OR", "-", "*", "\"quoted\"", "NEAR(", "title:OR", "a OR b", "(unbalanced", "core-audio", "'", "%%%", "   "] {
            XCTAssertNoThrow(try manager.searchMeetings(query: raw), "Query should be sanitized: \(raw)")
        }
        XCTAssertEqual(try manager.searchMeetings(query: "C++").count, 1)
        XCTAssertTrue(try manager.searchMeetings(query: "   ").isEmpty)
        XCTAssertTrue(try manager.searchMeetings(query: "%%%").isEmpty)
        XCTAssertNil(FTS5Query.sanitizedMatchExpression("---"))
        XCTAssertEqual(FTS5Query.sanitizedMatchExpression("core audio"), "\"core\" \"audio\"")
        XCTAssertEqual(FTS5Query.sanitizedMatchExpression("say \"hi\""), "\"say\" \"\"\"hi\"\"\"")
        try manager.close()
    }

    func testFTS5SearchLatencyUnder50ms() throws {
        let manager = try makeManager()
        for index in 0..<20 {
            let id = "m-\(index)"
            let platform: MeetingPlatform = [.zoom, .googleMeet, .slackHuddle][index % 3]
            _ = try manager.insertMeeting(Meeting(id: id, title: "Meeting \(index)", platform: platform, startedAt: Int64(index) * 1000))
            try manager.insertTurn(Turn(id: "t-\(index)", meetingID: id, channel: .remote, speakerName: "Priya Patel", startMs: 0, endMs: 500, text: "Priya reviewed the CoreAudio process tap roadmap item \(index)"))
        }
        // Warm up the FTS index pages.
        _ = try manager.searchMeetings(query: "Priya")
        let start = CFAbsoluteTimeGetCurrent()
        let hits = try manager.searchMeetings(query: "Priya")
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        XCTAssertEqual(hits.count, 20)
        XCTAssertLessThan(elapsedMs, 50, "FTS5 search took \(elapsedMs) ms")
        try manager.close()
    }

    // MARK: - Migration backup

    func testPreMigrationBackupWithCheckpointedWAL() throws {
        let dir = try makeTempDirectory()
        let url = dir.appendingPathComponent("openwispr.sqlite")
        let manager = try DatabaseManager(url: url, migrations: [SchemaMigrations.all[0]])
        _ = try manager.insertMeeting(Meeting(id: "m-old", title: "Old meeting", platform: .zoom, startedAt: 42))
        try manager.insertTurn(Turn(id: "t-old", meetingID: "m-old", channel: .you, speakerName: "You", startMs: 0, endMs: 10, text: "Before migration"))

        // The WAL may still hold uncheckpointed frames because `manager` is open.
        // `inspectAndBackupIfNeeded` must checkpoint TRUNCATE before copying.
        let oldVersion = try DatabaseManager.inspectAndBackupIfNeeded(databaseURL: url, targetVersion: 2)
        XCTAssertEqual(oldVersion, 1)

        let backupURL = DatabaseManager.backupURL(for: url, oldSchemaVersion: 1)
        XCTAssertEqual(backupURL.lastPathComponent, "openwispr.sqlite.bak-1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))

        // Backup must contain the pre-migration data and old schema version.
        let backupQueue = try DatabaseQueue(path: backupURL.path)
        let backupVersion = try backupQueue.read { db in try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0 }
        let backupMeetings = try backupQueue.read { db in try Meeting.fetchAll(db) }
        try backupQueue.close()
        XCTAssertEqual(backupVersion, 1)
        XCTAssertEqual(backupMeetings.map(\.id), ["m-old"])
        try manager.close()

        // Now open with a v2 migration applied.
        let v1 = SchemaMigrations.all[0]
        let v2 = SchemaMigration(version: 2, name: "v2_test_table") { db in
            try db.execute(sql: "CREATE TABLE IF NOT EXISTS schema_v2_probe (id TEXT PRIMARY KEY)")
        }
        let upgraded = try DatabaseManager(url: url, migrations: [v1, v2])
        XCTAssertEqual(upgraded.appliedSchemaVersion, 2)
        XCTAssertTrue(try upgraded.dbPool.read { db in
            try Bool.fetchOne(db, sql: "SELECT COUNT(*) > 0 FROM sqlite_master WHERE name = 'schema_v2_probe'") ?? false
        })
        XCTAssertEqual(try upgraded.meeting(id: "m-old")?.title, "Old meeting")
        try upgraded.close()
    }

    func testV1DatabaseGainsDictationHistoryAndKeepsMeetings() throws {
        let url = try makeTempDirectory().appendingPathComponent("openwispr.sqlite")
        let old = try DatabaseManager(url: url, migrations: [SchemaMigrations.all[0]])
        _ = try old.insertMeeting(Meeting(id: "m-old", title: "Old meeting", platform: .zoom, startedAt: 42))
        try old.close()

        let upgraded = try DatabaseManager(url: url)
        XCTAssertEqual(try upgraded.meeting(id: "m-old")?.title, "Old meeting")
        try upgraded.insertDictation(Dictation(id: "a", text: "first", createdAt: 1))
        try upgraded.insertDictation(Dictation(id: "b", text: "second", createdAt: 2))
        try upgraded.close()

        let reopened = try DatabaseManager(url: url)
        XCTAssertEqual(try reopened.dictations().map(\.text), ["second", "first"])
        try reopened.deleteDictation(id: "b")
        XCTAssertEqual(try reopened.dictations().map(\.id), ["a"])
        try reopened.wipeAllContent()
        XCTAssertTrue(try reopened.dictations().isEmpty)
        try reopened.close()
    }

    func testDictationsFromVersionTwoStayAndNewOnesRecordWhetherTheyWereInserted() throws {
        let url = try makeTempDirectory().appendingPathComponent("openwispr.sqlite")
        let old = try DatabaseManager(url: url, migrations: Array(SchemaMigrations.all.prefix(2)))
        try old.dbPool.write { db in
            try db.execute(sql: "INSERT INTO dictations (id, text, created_at) VALUES ('old', 'kept', 1)")
        }
        try old.close()

        let upgraded = try DatabaseManager(url: url)
        let kept = try XCTUnwrap(upgraded.dictations().first)
        XCTAssertEqual(kept.text, "kept")
        XCTAssertTrue(kept.wasInserted, "Nothing is known about older dictations, so they must not be flagged")
        try upgraded.insertDictation(Dictation(id: "new", text: "Hi.", createdAt: 2, wasInserted: false, rawText: "um hi"))
        XCTAssertEqual(try upgraded.dictations().first?.wasInserted, false)
        XCTAssertEqual(try upgraded.dictations().first?.rawText, "um hi")
        try upgraded.markDictationInserted(id: "new")
        XCTAssertEqual(try upgraded.dictations().first?.wasInserted, true)
        try upgraded.close()
    }

    func testFreshDatabaseDoesNotCreateBackup() throws {
        let dir = try makeTempDirectory()
        let url = dir.appendingPathComponent("openwispr.sqlite")
        let manager = try DatabaseManager(url: url, migrations: [SchemaMigrations.all[0]])
        try manager.close()
        let backup = DatabaseManager.backupURL(for: url, oldSchemaVersion: 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
    }

    func testNoBackupWhenSchemaIsCurrent() throws {
        let dir = try makeTempDirectory()
        let url = dir.appendingPathComponent("openwispr.sqlite")
        let manager = try DatabaseManager(url: url)
        try manager.close()
        let reopened = try DatabaseManager(url: url)
        XCTAssertEqual(reopened.appliedSchemaVersion, SchemaMigrations.currentVersion)
        let backup = DatabaseManager.backupURL(for: url, oldSchemaVersion: SchemaMigrations.currentVersion)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
        try reopened.close()
    }

    // MARK: - Dictionary

    func testDictionaryValidationAndPersistence() throws {
        let manager = try makeManager()

        // Length > 60 rejected
        XCTAssertThrowsError(try manager.addDictionaryEntry(misspelling: "", replacement: String(repeating: "a", count: 61))) { error in
            XCTAssertEqual(error as? StorageError, .invalidDictionaryEntry(.tooLong(field: .replacement)))
        }
        // Multi-line rejected
        XCTAssertThrowsError(try manager.addDictionaryEntry(misspelling: "foo\nbar", replacement: "Baz")) { error in
            XCTAssertEqual(error as? StorageError, .invalidDictionaryEntry(.multiLine(field: .misspelling)))
        }
        // Empty replacement rejected
        XCTAssertThrowsError(try manager.addDictionaryEntry(misspelling: "foo", replacement: "   ")) { error in
            XCTAssertEqual(error as? StorageError, .invalidDictionaryEntry(.emptyReplacement))
        }
        // Control character rejected
        XCTAssertThrowsError(try manager.addDictionaryEntry(misspelling: "a\tb", replacement: "X")) { error in
            XCTAssertEqual(error as? StorageError, .invalidDictionaryEntry(.controlCharacter(field: .misspelling)))
        }
        // Exactly 60 chars accepted
        let sixty = String(repeating: "b", count: 60)
        XCTAssertNoThrow(try manager.addDictionaryEntry(misspelling: "", replacement: sixty, now: 500))

        let first = try manager.addDictionaryEntry(misspelling: "whisper flow", replacement: "Wispr Flow", now: 1000)
        let second = try manager.addDictionaryEntry(misspelling: "core audio", replacement: "CoreAudio", now: 2000)
        // Case-insensitive duplicate refreshes the existing row instead of inserting.
        let duplicate = try manager.addDictionaryEntry(misspelling: "Whisper Flow", replacement: "wispr flow", now: 3000)
        XCTAssertEqual(duplicate.id, first.id)
        XCTAssertEqual(duplicate.updatedAt, 3000)
        XCTAssertEqual(try manager.dictionaryEntries().filter { $0.replacement.lowercased() == "wispr flow" }.count, 1)

        let entries = try manager.dictionaryEntries()
        XCTAssertEqual(entries.first?.id, first.id, "Most recently updated entry sorts first")
        XCTAssertEqual(entries.first?.updatedAt, 3000)
        XCTAssertTrue(entries.contains { $0.id == second.id })

        try manager.deleteDictionaryEntry(id: second.id)
        XCTAssertFalse(try manager.dictionaryEntries().contains { $0.id == second.id })
        try manager.close()
    }

    func testActiveDictionaryLimitIs200MostRecent() throws {
        let manager = try makeManager()
        for index in 0..<205 {
            _ = try manager.addDictionaryEntry(misspelling: "", replacement: "Term\(index)", now: Int64(index))
        }
        let active = try manager.activeDictionaryEntries()
        XCTAssertEqual(active.count, 200)
        XCTAssertEqual(active.first?.replacement, "Term204")
        XCTAssertFalse(active.contains { $0.replacement == "Term0" })
        try manager.close()
    }

    // MARK: - Voiceprints & ignored apps

    func testVoiceprintRoundTripAndEmbedding() throws {
        let manager = try makeManager()
        let vector: [Float] = [0.6, 0.8, 0.0, 0.0]
        let voiceprint = Voiceprint(
            id: "vp-1",
            displayName: "Priya Patel",
            embedding: Voiceprint.encode(vector: vector),
            sampleCount: 2,
            createdAt: 10,
            updatedAt: 20
        )
        try manager.saveVoiceprint(voiceprint)
        let fetched = try XCTUnwrap(try manager.voiceprint(id: "vp-1"))
        XCTAssertEqual(fetched.displayName, "Priya Patel")
        XCTAssertEqual(fetched.sampleCount, 2)
        XCTAssertEqual(fetched.vector, vector)

        _ = try manager.insertMeeting(Meeting(id: "m-1", title: "Call", platform: .zoom, startedAt: 1))
        try manager.insertTurn(Turn(id: "t-1", meetingID: "m-1", channel: .remote, speakerName: "Priya Patel", voiceprintID: "vp-1", matchConfidence: 0.91, startMs: 0, endMs: 100, text: "hi"))
        try manager.deleteVoiceprint(id: "vp-1")
        let turn = try XCTUnwrap(try manager.turns(meetingID: "m-1").first)
        XCTAssertNil(turn.voiceprintID, "Deleting a voiceprint sets turns.voiceprint_id to NULL")
        XCTAssertEqual(turn.matchConfidence, 0.91)
        try manager.close()
    }

    func testIgnoredApps() throws {
        let manager = try makeManager()
        XCTAssertFalse(try manager.isAppIgnored(bundleID: "com.google.Chrome"))
        try manager.ignoreApp(bundleID: "com.google.Chrome", now: 100)
        try manager.ignoreApp(bundleID: "com.google.Chrome", now: 200)
        XCTAssertTrue(try manager.isAppIgnored(bundleID: "com.google.Chrome"))
        XCTAssertEqual(try manager.ignoredApps().count, 1)
        try manager.unignoreApp(bundleID: "com.google.Chrome")
        XCTAssertFalse(try manager.isAppIgnored(bundleID: "com.google.Chrome"))
        try manager.close()
    }

    func testRenameSpeakerIsScopedToCurrentMeeting() throws {
        let manager = try makeManager()
        _ = try manager.insertMeeting(Meeting(id: "m-1", title: "New", platform: .zoom, startedAt: 200))
        _ = try manager.insertMeeting(Meeting(id: "m-2", title: "Old", platform: .zoom, startedAt: 100))
        try manager.insertTurn(Turn(id: "a", meetingID: "m-1", channel: .remote, speakerName: "Speaker 2", startMs: 0, endMs: 10, text: "one"))
        try manager.insertTurn(Turn(id: "b", meetingID: "m-1", channel: .remote, speakerName: "Speaker 2", startMs: 10, endMs: 20, text: "two"))
        try manager.insertTurn(Turn(id: "c", meetingID: "m-2", channel: .remote, speakerName: "Speaker 2", startMs: 0, endMs: 10, text: "old"))

        let changed = try manager.renameSpeaker(meetingID: "m-1", from: "Speaker 2", to: "Priya Patel")
        XCTAssertEqual(changed, 2)
        XCTAssertEqual(try manager.turns(meetingID: "m-1").map(\.speakerName), ["Priya Patel", "Priya Patel"])
        XCTAssertEqual(try manager.turns(meetingID: "m-2").map(\.speakerName), ["Speaker 2"], "Older meetings stay untouched")
        // FTS reflects the new speaker name in the current meeting only.
        XCTAssertEqual(try manager.searchMeetings(query: "Priya").map(\.meeting.id), ["m-1"])
        try manager.close()
    }

    func testOrphanedMeetingsQuery() throws {
        let manager = try makeManager()
        _ = try manager.insertMeeting(Meeting(id: "m-rec", title: "Recording", platform: .zoom, startedAt: 1, status: .recording))
        _ = try manager.insertMeeting(Meeting(id: "m-int", title: "Interrupted", platform: .zoom, startedAt: 2, status: .interrupted))
        _ = try manager.insertMeeting(Meeting(id: "m-done", title: "Done", platform: .zoom, startedAt: 3, status: .completed))
        let orphaned = try manager.orphanedMeetings()
        XCTAssertEqual(Set(orphaned.map(\.id)), ["m-rec", "m-int"])
        try manager.close()
    }

    // MARK: - Accessibility tokens + privacy logger

    func testEditorialPaperContrastMeetsWCAG22AA() {
        for pair in DesignTokens.requiredContrastPairs {
            let ratio = pair.foreground.contrastRatio(against: pair.background)
            XCTAssertGreaterThanOrEqual(ratio, pair.minimum, "\(pair.name) contrast \(ratio) < \(pair.minimum)")
        }
    }

    func testPrivacyLoggerPublicPayloadContainsOnlyStaticEventName() {
        for event in [PrivacyEvent.appLaunched, .databaseOpened, .migrationBackup, .byoRequest] {
            let publicMessage = PrivacyLogger.publicMessage(for: event)
            XCTAssertEqual(publicMessage, event.rawValue)
            XCTAssertFalse(publicMessage.contains(" "))
        }
        // Logging private detail must not throw or leak into the public payload.
        let logger = PrivacyLogger(category: .storage)
        logger.log(.databaseOpened, detail: "secret transcript text")
        XCTAssertEqual(PrivacyLogger.publicMessage(for: .databaseOpened), "database_opened")
    }

    func testDefaultDataDirectoryHonorsEnvironmentOverride() {
        // Sanity: default path ends with OpenWispr (unless an env override is set by the test runner).
        let dir = DatabaseManager.defaultDataDirectory()
        if ProcessInfo.processInfo.environment["OPEN_WISPR_DATA_DIR"] == nil {
            XCTAssertEqual(dir.lastPathComponent, "OpenWispr")
        }
        XCTAssertEqual(DatabaseManager.defaultDatabaseURL().lastPathComponent, "openwispr.sqlite")
    }

    func testABulkRenameRebuildsTheSearchRowOnce() throws {
        let manager = try makeManager()
        defer { try? manager.close() }
        _ = try manager.insertMeeting(Meeting(id: "m", title: "Long", platform: .zoom, startedAt: 0))
        let words = Array(repeating: "word", count: 15).joined(separator: " ")
        let turns = (0..<2000).map {
            Turn(id: "t\($0)", meetingID: "m", channel: .remote, speakerName: "Alpha", startMs: Int64($0), endMs: Int64($0) + 1, text: words)
        }
        let start = Date()
        try manager.replaceTurns(meetingID: "m", with: turns)
        XCTAssertEqual(try manager.renameSpeaker(meetingID: "m", from: "Alpha", to: "Bravo"), 2000)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3, "one rebuild for each operation, not one for each turn")
        XCTAssertEqual(try manager.searchMeetings(query: "Bravo").count, 1)
        XCTAssertTrue(try manager.searchMeetings(query: "Alpha").isEmpty)
        // The triggers are back.
        try manager.insertTurn(Turn(id: "last", meetingID: "m", channel: .you, speakerName: "You", startMs: 9000, endMs: 9001, text: "zebra"))
        XCTAssertEqual(try manager.searchMeetings(query: "zebra").count, 1)
    }

    func testAddingATermAgainChangesItsCapitals() throws {
        let manager = try makeManager()
        defer { try? manager.close() }
        _ = try manager.addDictionaryEntry(misspelling: "open whisper", replacement: "Openwispr", now: 1)
        _ = try manager.addDictionaryEntry(misspelling: "open whisper", replacement: "OpenWispr", now: 2)
        XCTAssertEqual(try manager.dictionaryEntries().map(\.replacement), ["OpenWispr"])
    }

    func testWipeRemovesDataBehindASymbolicLink() throws {
        let outside = try makeTempDirectory().appendingPathComponent("OpenWispr", isDirectory: true)
        let audio = outside.appendingPathComponent("audio/m", isDirectory: true)
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 1000).write(to: audio.appendingPathComponent("you.caf"))
        let link = try makeTempDirectory().appendingPathComponent("OpenWispr")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let suite = "openwispr-wipe-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func service(_ root: URL) -> UninstallService {
            UninstallService(dataRoot: root, keychain: InMemoryKeychainStore(), defaults: defaults, launchAtLogin: nil)
        }
        XCTAssertEqual(service(link).computeFootprintBytes(), 1000)
        XCTAssertTrue(try service(link).wipe().removedDataDirectory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.path), "The recordings themselves must be gone")
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: link.path))

        // A folder that also holds other things is left alone, and Uninstall says so.
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        try Data([1]).write(to: outside.appendingPathComponent("taxes.pdf"))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertThrowsError(try service(link).wipe())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path).sorted(), ["audio", "taxes.pdf"])
        try FileManager.default.removeItem(at: link)

        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/"))
        XCTAssertThrowsError(try service(link).wipe())
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: link.path))
    }

    func testAMeetingStaysListedWhenItsAudioCannotBeDeleted() throws {
        let root = try makeTempDirectory()
        let manager = try DatabaseManager(url: root.appendingPathComponent("openwispr.sqlite"))
        defer { try? manager.close() }
        let audioRoot = root.appendingPathComponent("audio", isDirectory: true)
        let directory = audioRoot.appendingPathComponent("m-1", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([1]).write(to: directory.appendingPathComponent("you-00001.caf"))
        _ = try manager.insertMeeting(Meeting(id: "m-1", title: "Call", platform: .zoom, startedAt: 1, endedAt: 2, status: .completed, audioDir: directory.path))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        XCTAssertThrowsError(try manager.deleteMeeting(id: "m-1", audioRootDirectory: audioRoot))
        XCTAssertNotNil(try manager.meeting(id: "m-1"), "Otherwise nothing points to the audio any more")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        try manager.deleteMeeting(id: "m-1", audioRootDirectory: audioRoot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))

        // A folder that is already gone does not stop the delete.
        _ = try manager.insertMeeting(Meeting(id: "m-2", title: "Call", platform: .zoom, startedAt: 1, audioDir: directory.path))
        try manager.deleteMeeting(id: "m-2", audioRootDirectory: audioRoot)
        XCTAssertNil(try manager.meeting(id: "m-2"))
    }

    func testALateDraftDoesNotUndoARename() async throws {
        struct Slow: DictationTranscribing {
            func transcribe(samples: [Float]) async throws -> String {
                try await Task.sleep(nanoseconds: 300_000_000)
                return "draft"
            }
        }
        let root = try makeTempDirectory()
        let manager = try DatabaseManager(url: root.appendingPathComponent("openwispr.sqlite"))
        let controller = MeetingCaptureController(database: manager, dataRoot: root, clock: { 0 }, diskProvider: FakeDiskSpace(bytes: 20_000_000_000))
        controller.setDraftTranscriber(Slow())
        let meeting = try controller.startMeeting(platform: .zoom, title: "Call", atMs: 0)
        controller.appendRemote([0.2, 0.2], atMs: 1000)
        controller.appendRemote([0.1], atMs: 6500) // Writes the first turn and starts its draft.
        XCTAssertEqual(try manager.renameSpeaker(meetingID: meeting.id, from: "Remote", to: "Alice"), 1)
        for _ in 0..<200 where try manager.turns(meetingID: meeting.id).first?.text.isEmpty != false {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let turn = try XCTUnwrap(manager.turns(meetingID: meeting.id).first)
        XCTAssertEqual(turn.text, "draft")
        XCTAssertEqual(turn.speakerName, "Alice")
    }

    func testTheLengthLimitCountsLikeTheDatabase() throws {
        let manager = try makeManager()
        defer { try? manager.close() }
        XCTAssertThrowsError(try manager.addDictionaryEntry(misspelling: "term", replacement: String(repeating: "❤️", count: 40))) { error in
            XCTAssertEqual(error as? StorageError, .invalidDictionaryEntry(.tooLong(field: .replacement)))
        }
    }
}
