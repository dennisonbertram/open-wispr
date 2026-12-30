import XCTest
@testable import OpenWisprCore

struct FakeDiarizer: DiarizationProviding {
    let segments: [DiarizedSegment]
    let error: Error?

    init(segments: [DiarizedSegment] = [], error: Error? = nil) {
        self.segments = segments
        self.error = error
    }

    func diarize(audioSamples: [Float]) async throws -> [DiarizedSegment] {
        if let error { throw error }
        return segments
    }
}

final class DiarizationAndSpeakerTests: XCTestCase {
    private var tempDirectories: [URL] = []

    override func tearDown() {
        super.tearDown()
        for url in tempDirectories { try? FileManager.default.removeItem(at: url) }
        tempDirectories.removeAll()
    }

    private func makeDatabase() throws -> DatabaseManager {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openwispr-diarization-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        tempDirectories.append(root)
        return try DatabaseManager(url: root.appendingPathComponent("openwispr.sqlite"))
    }

    private func voiceprint(_ id: String, _ name: String, _ vector: [Float], sampleCount: Int = 1) -> Voiceprint {
        Voiceprint(
            id: id,
            displayName: name,
            embedding: Voiceprint.encode(vector: CosineVoiceprintMatcher.l2Normalized(vector)),
            sampleCount: sampleCount,
            createdAt: 1,
            updatedAt: 1
        )
    }

    // MARK: - Cosine matching (REQ-011)

    func testCosineVoiceprintMatcherThresholdsAndBestMatch() {
        XCTAssertEqual(CosineVoiceprintMatcher.matchThreshold, 0.72)
        XCTAssertEqual(CosineVoiceprintMatcher.cosineSimilarity([1, 0], [1, 0]), 1.0, accuracy: 1e-6)
        XCTAssertEqual(CosineVoiceprintMatcher.cosineSimilarity([1, 0], [0, 1]), 0.0, accuracy: 1e-6)
        XCTAssertEqual(CosineVoiceprintMatcher.cosineSimilarity([1, 0], [-1, 0]), -1.0, accuracy: 1e-6)
        XCTAssertEqual(CosineVoiceprintMatcher.cosineSimilarity([1, 0], [1, 0, 0]), 0.0, "Dimension mismatch must not match")
        XCTAssertEqual(CosineVoiceprintMatcher.cosineSimilarity([0, 0], [1, 0]), 0.0)
        // Scale invariance (L2 normalization).
        XCTAssertEqual(CosineVoiceprintMatcher.cosineSimilarity([3, 4], [6, 8]), 1.0, accuracy: 1e-6)
        XCTAssertEqual(CosineVoiceprintMatcher.l2Normalized([3, 4]), [0.6, 0.8])

        let priya = voiceprint("vp-priya", "Priya Patel", [1, 0])
        let alex = voiceprint("vp-alex", "Alex Rivera", [0, 1])
        let voiceprints = [priya, alex]

        // Above threshold (0.72) matches the closest voiceprint.
        let atThreshold = [Float(0.72), Float((1.0 - 0.72 * 0.72).squareRoot())]
        let match = CosineVoiceprintMatcher.match(embedding: atThreshold, voiceprints: voiceprints)
        XCTAssertEqual(match?.voiceprintID, "vp-priya")
        XCTAssertEqual(match?.displayName, "Priya Patel")
        XCTAssertEqual(try XCTUnwrap(match?.similarity), 0.72, accuracy: 1e-5)

        // Just below threshold -> no match.
        let below = [Float(0.71), Float((1.0 - 0.71 * 0.71).squareRoot())]
        XCTAssertNil(CosineVoiceprintMatcher.match(embedding: below, voiceprints: voiceprints))

        // Best match wins, not merely the first above threshold.
        let closerToAlex = [Float(0.3), Float(0.9539392)]
        XCTAssertEqual(CosineVoiceprintMatcher.match(embedding: closerToAlex, voiceprints: voiceprints)?.voiceprintID, "vp-alex")

        // Unnormalized stored voiceprints still match.
        let unnormalized = Voiceprint(id: "vp-u", displayName: "Raw", embedding: Voiceprint.encode(vector: [10, 0]), sampleCount: 1, createdAt: 1, updatedAt: 1)
        XCTAssertEqual(CosineVoiceprintMatcher.match(embedding: [0.9, 0.1], voiceprints: [unnormalized])?.voiceprintID, "vp-u")
        XCTAssertNil(CosineVoiceprintMatcher.match(embedding: [1, 0], voiceprints: []))
    }

    // MARK: - Cluster → turn assignment

    func testAssignRemoteTurnsMapsOverlapVoiceprintsAndPreservesYouAndPause() {
        let priya = voiceprint("vp-priya", "Priya Patel", [1, 0])
        let turns = [
            Turn(id: "you-1", meetingID: "m", channel: .you, speakerName: "You", startMs: 0, endMs: 2000, text: "hello"),
            Turn(id: "r-1", meetingID: "m", channel: .remote, speakerName: "Remote", startMs: 0, endMs: 3000, text: "one"),
            Turn(id: "r-2", meetingID: "m", channel: .remote, speakerName: "Remote", startMs: 3000, endMs: 6000, text: "two"),
            Turn(id: "pause-1", meetingID: "m", channel: .pause, speakerName: "You", startMs: 6000, endMs: 6500, text: "[Dictation pause — 1s]"),
            Turn(id: "r-3", meetingID: "m", channel: .remote, speakerName: "Remote", startMs: 6000, endMs: 8000, text: "three")
        ]
        let segments = [
            DiarizedSegment(clusterID: "spk0", startMs: 200, endMs: 2900, embedding: [1, 0]),
            DiarizedSegment(clusterID: "spk1", startMs: 3000, endMs: 5900, embedding: [0, 1]),
            DiarizedSegment(clusterID: "spk0", startMs: 6000, endMs: 7900, embedding: [1, 0])
        ]

        let updated = SpeakerIdentificationService.assignRemoteTurns(
            meetingID: "m",
            turns: turns,
            diarizedSegments: segments,
            voiceprints: [priya]
        )

        // You and pause turns are untouched.
        XCTAssertEqual(updated[0], turns[0])
        XCTAssertEqual(updated[3], turns[3])

        // First remote cluster matched the Priya voiceprint (cosine 1.0 >= 0.72).
        XCTAssertEqual(updated[1].speakerName, "Priya Patel")
        XCTAssertEqual(updated[1].clusterID, "spk0")
        XCTAssertEqual(updated[1].voiceprintID, "vp-priya")
        XCTAssertEqual(try XCTUnwrap(updated[1].matchConfidence), 1.0, accuracy: 1e-5)
        XCTAssertEqual(updated[1].text, "one", "Transcript text must be preserved")

        // Unmatched second cluster is labeled Speaker 3 (You=#1, spk0=#2, spk1=#3).
        XCTAssertEqual(updated[2].speakerName, "Speaker 3")
        XCTAssertEqual(updated[2].clusterID, "spk1")
        XCTAssertNil(updated[2].voiceprintID)
        XCTAssertNil(updated[2].matchConfidence)

        // Later spk0 turn also identified as Priya.
        XCTAssertEqual(updated[4].speakerName, "Priya Patel")
        XCTAssertEqual(updated[4].clusterID, "spk0")

        // First remote cluster when unmatched is Speaker 2.
        let unmatched = SpeakerIdentificationService.assignRemoteTurns(
            meetingID: "m",
            turns: turns,
            diarizedSegments: segments,
            voiceprints: []
        )
        XCTAssertEqual(unmatched[1].speakerName, "Speaker 2")
        XCTAssertEqual(unmatched[2].speakerName, "Speaker 3")
        XCTAssertNil(unmatched[1].voiceprintID)
    }

    func testAssignRoomMicTurnsKeepsDominantYouClusterAndLabelsOthers() {
        let sam = voiceprint("vp-sam", "Sam Lee", [0, 1])
        let turns = [
            Turn(id: "you-1", meetingID: "m", channel: .you, speakerName: "You", startMs: 0, endMs: 2500, text: "room one"),
            Turn(id: "you-2", meetingID: "m", channel: .you, speakerName: "You", startMs: 2500, endMs: 4500, text: "room two"),
            Turn(id: "r-1", meetingID: "m", channel: .remote, clusterID: "spk0", speakerName: "Priya Patel", startMs: 0, endMs: 2000, text: "remote")
        ]
        // Cluster A is dominant (0-2000 + 4000-6000 = 4000 ms); cluster B is 2000-4000.
        let segments = [
            DiarizedSegment(clusterID: "A", startMs: 0, endMs: 2000, embedding: [1, 0]),
            DiarizedSegment(clusterID: "B", startMs: 2000, endMs: 4000, embedding: [0, 1]),
            DiarizedSegment(clusterID: "A", startMs: 4000, endMs: 6000, embedding: [1, 0])
        ]

        let updated = SpeakerIdentificationService.assignRoomMicTurns(
            meetingID: "m",
            turns: turns,
            diarizedSegments: segments,
            voiceprints: [sam]
        )

        XCTAssertEqual(updated[0].speakerName, "You", "Dominant mic cluster stays You")
        XCTAssertEqual(updated[0].clusterID, "A")
        XCTAssertEqual(updated[1].speakerName, "Sam Lee", "Non-dominant cluster matches saved voiceprint")
        XCTAssertEqual(updated[1].clusterID, "B")
        XCTAssertEqual(updated[1].voiceprintID, "vp-sam")
        XCTAssertEqual(updated[2], turns[2], "Remote turns are untouched by room-mic diarization")

        // Without a voiceprint match the second cluster becomes Speaker 2.
        let unmatched = SpeakerIdentificationService.assignRoomMicTurns(meetingID: "m", turns: turns, diarizedSegments: segments, voiceprints: [])
        XCTAssertEqual(unmatched[1].speakerName, "Room Speaker 2")
    }

    // MARK: - Voiceprint persistence & rename cascade (TEST-009)

    func testVoiceprintSaveAveragesEmbeddingsAndIncrementsSampleCount() throws {
        let db = try makeDatabase()
        let first = try SpeakerIdentificationService.saveOrUpdateVoiceprint(
            displayName: "Priya Patel",
            embedding: [2, 0],
            database: db,
            now: 100
        )
        XCTAssertEqual(first.sampleCount, 1)
        XCTAssertEqual(first.vector, [1, 0])
        XCTAssertEqual(first.createdAt, 100)
        XCTAssertEqual(first.updatedAt, 100)

        let second = try SpeakerIdentificationService.saveOrUpdateVoiceprint(
            displayName: "priya patel",
            embedding: [0, 4],
            database: db,
            now: 200
        )
        XCTAssertEqual(second.id, first.id, "Case-insensitive name must update the same voiceprint")
        XCTAssertEqual(second.sampleCount, 2)
        XCTAssertEqual(second.updatedAt, 200)
        XCTAssertEqual(second.createdAt, 100)
        // Weighted average: 1 * [1,0] + 1 * [0,1] -> normalized [0.7071, 0.7071].
        XCTAssertEqual(second.vector[0], Float(1.0 / 2.0.squareRoot()), accuracy: 1e-4)
        XCTAssertEqual(second.vector[1], Float(1.0 / 2.0.squareRoot()), accuracy: 1e-4)
        let norm = second.vector.reduce(Float(0)) { $0 + $1 * $1 }
        XCTAssertEqual(norm, 1.0, accuracy: 1e-4)
        XCTAssertEqual(try db.voiceprints().count, 1)
    }

    func testRenameCascadesOnlyCurrentMeetingAndSavesVoiceprintOnlyWhenOptedIn() throws {
        let db = try makeDatabase()
        _ = try db.insertMeeting(Meeting(id: "m-new", title: "New meeting", platform: .zoom, startedAt: 200))
        _ = try db.insertMeeting(Meeting(id: "m-old", title: "Older meeting", platform: .zoom, startedAt: 100))
        try db.insertTurn(Turn(id: "n1", meetingID: "m-new", channel: .remote, clusterID: "c2", speakerName: "Speaker 2", startMs: 0, endMs: 1000, text: "hello"))
        try db.insertTurn(Turn(id: "n2", meetingID: "m-new", channel: .remote, clusterID: "c2", speakerName: "Speaker 2", startMs: 1000, endMs: 2000, text: "world"))
        try db.insertTurn(Turn(id: "n3", meetingID: "m-new", channel: .remote, clusterID: "c3", speakerName: "Speaker 3", startMs: 2000, endMs: 3000, text: "third"))
        try db.insertTurn(Turn(id: "o1", meetingID: "m-old", channel: .remote, clusterID: "c2", speakerName: "Speaker 2", startMs: 0, endMs: 1000, text: "old"))

        // Opt-in checkbox left unchecked: rename current meeting only, save NO voiceprint.
        let unchecked = try SpeakerIdentificationService.renameSpeaker(
            meetingID: "m-new",
            from: "Speaker 2",
            to: "Priya Patel",
            rememberVoice: false,
            embedding: [1, 0],
            database: db,
            now: 1000
        )
        XCTAssertEqual(unchecked.updatedTurns, 2)
        XCTAssertFalse(unchecked.voiceprintSaved)
        XCTAssertNil(unchecked.voiceprintID)
        XCTAssertEqual(try db.turns(meetingID: "m-new").filter { $0.speakerName == "Priya Patel" }.count, 2)
        XCTAssertEqual(try db.turns(meetingID: "m-old").map(\.speakerName), ["Speaker 2"], "Older meetings stay untouched")
        XCTAssertTrue(try db.voiceprints().isEmpty, "Voiceprint must not be saved unless opted in")

        // Opt-in checked: rename second speaker and save the local voiceprint.
        let checked = try SpeakerIdentificationService.renameSpeaker(
            meetingID: "m-new",
            from: "Speaker 3",
            to: "Alex Rivera",
            rememberVoice: true,
            embedding: [0, 1],
            database: db,
            now: 2000
        )
        XCTAssertEqual(checked.updatedTurns, 1)
        XCTAssertTrue(checked.voiceprintSaved)
        let voiceprints = try db.voiceprints()
        XCTAssertEqual(voiceprints.map(\.displayName), ["Alex Rivera"])
        XCTAssertEqual(voiceprints.first?.sampleCount, 1)
        XCTAssertEqual(voiceprints.first?.vector, [0, 1])
        let alexTurns = try db.turns(meetingID: "m-new").filter { $0.speakerName == "Alex Rivera" }
        XCTAssertEqual(alexTurns.count, 1)
        XCTAssertEqual(alexTurns.first?.voiceprintID, voiceprints.first?.id)
        XCTAssertEqual(try XCTUnwrap(alexTurns.first?.matchConfidence), 1.0, accuracy: 1e-6)
        XCTAssertEqual(try db.turns(meetingID: "m-old").map(\.speakerName), ["Speaker 2"], "Still untouched after second rename")

        // Opting in again for an existing name averages the embedding.
        let again = try SpeakerIdentificationService.renameSpeaker(
            meetingID: "m-new",
            from: "Priya Patel",
            to: "Alex Rivera",
            rememberVoice: true,
            embedding: [1, 0],
            database: db,
            now: 3000
        )
        XCTAssertTrue(again.voiceprintSaved)
        let updatedVoiceprint = try XCTUnwrap(try db.voiceprints().first { $0.displayName == "Alex Rivera" })
        XCTAssertEqual(updatedVoiceprint.sampleCount, 2)
        XCTAssertEqual(updatedVoiceprint.updatedAt, 3000)
    }

    func testMergeSpeakersCurrentMeetingOnlyAndMergeMenuCandidates() throws {
        let db = try makeDatabase()
        _ = try db.insertMeeting(Meeting(id: "m-1", title: "Current", platform: .zoom, startedAt: 200))
        _ = try db.insertMeeting(Meeting(id: "m-2", title: "Older", platform: .zoom, startedAt: 100))
        try db.insertTurn(Turn(id: "t1", meetingID: "m-1", channel: .remote, speakerName: "Priya Patel", startMs: 0, endMs: 10, text: "a"))
        try db.insertTurn(Turn(id: "t2", meetingID: "m-1", channel: .remote, speakerName: "Speaker 3", startMs: 10, endMs: 20, text: "b"))
        try db.insertTurn(Turn(id: "t3", meetingID: "m-1", channel: .remote, speakerName: "Speaker 4", startMs: 20, endMs: 30, text: "c"))
        try db.insertTurn(Turn(id: "o1", meetingID: "m-2", channel: .remote, speakerName: "Speaker 3", startMs: 0, endMs: 10, text: "old"))

        XCTAssertEqual(
            SpeakerIdentificationService.mergeCandidates(currentSpeaker: "Priya Patel", remoteSpeakersInMeeting: ["Priya Patel", "Speaker 3", "Speaker 4"]),
            ["Speaker 3", "Speaker 4"]
        )
        XCTAssertEqual(SpeakerIdentificationService.mergeCandidates(currentSpeaker: "Solo", remoteSpeakersInMeeting: ["Solo"]), [])
        XCTAssertEqual(
            SpeakerIdentificationService.mergeCandidates(currentSpeaker: "A", remoteSpeakersInMeeting: ["A", "B", "b", ""]),
            ["B"]
        )

        let outcome = try SpeakerIdentificationService.mergeSpeaker(
            meetingID: "m-1",
            source: "Speaker 3",
            into: "Priya Patel",
            rememberVoice: false,
            embedding: nil,
            database: db,
            now: 500
        )
        XCTAssertEqual(outcome.updatedTurns, 1)
        XCTAssertFalse(outcome.voiceprintSaved)
        XCTAssertEqual(try db.turns(meetingID: "m-1").map(\.speakerName), ["Priya Patel", "Priya Patel", "Speaker 4"])
        XCTAssertEqual(try db.turns(meetingID: "m-2").map(\.speakerName), ["Speaker 3"], "Older meetings untouched by merge")
    }

    // MARK: - Identify Speaker modal data

    func testSuggestionsExcludeCurrentUserAlreadyNamedAndRespectOptInDefault() {
        let priya = voiceprint("vp-priya", "Priya Patel", [1, 0])
        let sam = voiceprint("vp-sam", "Sam Lee", [0, 1])
        let suggestions = SpeakerIdentificationService.suggestions(
            currentSpeaker: "Speaker 3",
            calendarAttendees: ["Priya Patel", "Alex Rivera", "You", "me", "", "priya patel"],
            savedVoiceprints: [priya, sam],
            remoteSpeakersInMeeting: ["Alex Rivera", "Speaker 3"]
        )
        XCTAssertEqual(suggestions.map(\.name), ["Priya Patel", "Sam Lee"])
        XCTAssertEqual(suggestions.map(\.source), [.calendar, .voiceprint])
        XCTAssertEqual(suggestions.first?.voiceprintID, nil)
        XCTAssertEqual(suggestions.last?.voiceprintID, "vp-sam")

        // Biometric consent checkbox is always unchecked by default.
        var draft = IdentifySpeakerDraft(currentSpeaker: "Speaker 3")
        XCTAssertFalse(draft.rememberVoice)
        XCTAssertFalse(draft.canApply)
        XCTAssertNil(draft.resolvedTargetName)
        draft.name = "  Priya Patel  "
        XCTAssertEqual(draft.trimmedName, "Priya Patel")
        XCTAssertTrue(draft.canApply)
        XCTAssertEqual(draft.resolvedTargetName, "Priya Patel")
        XCTAssertFalse(draft.isMerge)
        draft.mergeInto = "Alex Rivera"
        XCTAssertTrue(draft.isMerge)
        XCTAssertEqual(draft.resolvedTargetName, "Alex Rivera", "Merge target wins over typed name")
        draft.rememberVoice = true
        XCTAssertTrue(draft.rememberVoice)
    }

    func testCalendarSuggestionsExcludeAllDayDeclinedAndInactiveEvents() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        // Active event included.
        XCTAssertTrue(CalendarEventProvider.shouldInclude(isAllDay: false, isFree: false, start: now.addingTimeInterval(-600), end: now.addingTimeInterval(600), at: now, declinedByCurrentUser: false))
        // All-day excluded.
        XCTAssertFalse(CalendarEventProvider.shouldInclude(isAllDay: true, isFree: false, start: now.addingTimeInterval(-600), end: now.addingTimeInterval(600), at: now, declinedByCurrentUser: false))
        // Declined by current user excluded.
        XCTAssertFalse(CalendarEventProvider.shouldInclude(isAllDay: false, isFree: false, start: now.addingTimeInterval(-600), end: now.addingTimeInterval(600), at: now, declinedByCurrentUser: true))
        // Free / outside window excluded.
        XCTAssertFalse(CalendarEventProvider.shouldInclude(isAllDay: false, isFree: true, start: now.addingTimeInterval(-600), end: now.addingTimeInterval(600), at: now, declinedByCurrentUser: false))
        XCTAssertFalse(CalendarEventProvider.shouldInclude(isAllDay: false, isFree: false, start: now.addingTimeInterval(600), end: now.addingTimeInterval(1200), at: now, declinedByCurrentUser: false))
        XCTAssertFalse(CalendarEventProvider.shouldInclude(isAllDay: false, isFree: false, start: now.addingTimeInterval(-1200), end: now.addingTimeInterval(-600), at: now, declinedByCurrentUser: false))
    }

    // MARK: - Post-meeting orchestration

    func testPostMeetingDiarizerReplacesTurnsAndCachesEmbeddings() async throws {
        let db = try makeDatabase()
        _ = try db.insertMeeting(Meeting(id: "m-1", title: "Call", platform: .zoom, startedAt: 0, endedAt: 6000, status: .completed))
        try db.insertTurn(Turn(id: "r1", meetingID: "m-1", channel: .remote, speakerName: "Remote", startMs: 0, endMs: 3000, text: "Hello there"))
        try db.insertTurn(Turn(id: "r2", meetingID: "m-1", channel: .remote, speakerName: "Remote", startMs: 3000, endMs: 6000, text: "Second speaker"))
        try db.insertTurn(Turn(id: "u1", meetingID: "m-1", channel: .you, speakerName: "You", startMs: 0, endMs: 6000, text: "My words"))
        try db.saveVoiceprint(voiceprint("vp-priya", "Priya Patel", [1, 0]))

        let segments = [
            DiarizedSegment(clusterID: "cid-a", startMs: 0, endMs: 2900, embedding: [1, 0]),
            DiarizedSegment(clusterID: "cid-b", startMs: 3000, endMs: 5900, embedding: [0, 1])
        ]
        let post = PostMeetingDiarizer(database: db, diarizer: FakeDiarizer(segments: segments))

        let applied = await post.processMeeting(meetingID: "m-1", remoteSamples: [0.1, 0.2, 0.3])
        XCTAssertTrue(applied)
        let turns = try db.turns(meetingID: "m-1")
        let remote = turns.filter { $0.channelValue == .remote }
        XCTAssertEqual(remote.first { $0.id == "r1" }?.speakerName, "Priya Patel")
        XCTAssertEqual(remote.first { $0.id == "r1" }?.voiceprintID, "vp-priya")
        XCTAssertEqual(remote.first { $0.id == "r1" }?.clusterID, "cid-a")
        XCTAssertEqual(remote.first { $0.id == "r2" }?.speakerName, "Speaker 3")
        XCTAssertEqual(remote.first { $0.id == "r2" }?.clusterID, "cid-b")
        XCTAssertEqual(turns.first { $0.id == "u1" }?.speakerName, "You")
        // Embeddings cached for opt-in voiceprint saving.
        XCTAssertEqual(post.cachedEmbedding(meetingID: "m-1", speakerName: "Priya Patel"), [1, 0])
        XCTAssertEqual(post.cachedEmbedding(meetingID: "m-1", speakerName: "Speaker 3"), [0, 1])
        // FTS reflects the new speaker name.
        XCTAssertEqual(try db.searchMeetings(query: "Priya").map(\.meeting.id), ["m-1"])

        // Graceful no-ops.
        let emptyResult = await post.processMeeting(meetingID: "m-1", remoteSamples: [])
        XCTAssertFalse(emptyResult)
        let failing = PostMeetingDiarizer(database: db, diarizer: FakeDiarizer(error: DiarizationError.failed("boom")))
        let failingResult = await failing.processMeeting(meetingID: "m-1", remoteSamples: [0.1])
        XCTAssertFalse(failingResult)
        let noDiarizer = PostMeetingDiarizer(database: db, diarizer: nil)
        let noDiarizerResult = await noDiarizer.processMeeting(meetingID: "m-1", remoteSamples: [0.1])
        XCTAssertFalse(noDiarizerResult)
        let missingResult = await post.processMeeting(meetingID: "missing", remoteSamples: [0.1])
        XCTAssertFalse(missingResult)
    }

    actor FakeSegmentTranscriber: DictationTranscribing {
        private(set) var calls = 0
        func transcribe(samples: [Float]) async throws -> String {
            calls += 1
            return "transcribed speech \(samples.count)"
        }
    }

    func testPostMeetingTranscribesYouAndRemoteAudioIntoSearchableTurns() async throws {
        let db = try makeDatabase()
        _ = try db.insertMeeting(Meeting(id: "m-1", title: "Standup", platform: .googleMeet, startedAt: 0, endedAt: 6000, status: .completed))
        // Live draft turns committed with empty text (the old behavior).
        try db.insertTurn(Turn(id: "u-draft", meetingID: "m-1", channel: .you, speakerName: "You", startMs: 0, endMs: 5500, text: ""))
        try db.insertTurn(Turn(id: "r-draft-1", meetingID: "m-1", channel: .remote, speakerName: "Remote", startMs: 0, endMs: 3000, text: ""))
        try db.insertTurn(Turn(id: "r-draft-2", meetingID: "m-1", channel: .remote, speakerName: "Remote", startMs: 3000, endMs: 6000, text: ""))
        try db.insertTurn(Turn(id: "p-1", meetingID: "m-1", channel: .pause, speakerName: "You", startMs: 5500, endMs: 6000, text: "[Dictation pause — 1s]"))

        let transcriber = FakeSegmentTranscriber()
        let segments = [
            DiarizedSegment(clusterID: "cid-a", startMs: 0, endMs: 2900, embedding: [1, 0]),
            DiarizedSegment(clusterID: "cid-b", startMs: 3000, endMs: 5900, embedding: [0, 1])
        ]
        let post = PostMeetingDiarizer(
            database: db,
            diarizer: FakeDiarizer(segments: segments),
            transcriber: transcriber
        )
        // 6 seconds at 16 kHz.
        let samples = [Float](repeating: 0.2, count: 96_000)
        let applied = await post.processMeeting(meetingID: "m-1", remoteSamples: samples, youSamples: samples)
        XCTAssertTrue(applied)

        let turns = try db.turns(meetingID: "m-1")
        let youTurn = try XCTUnwrap(turns.first { $0.channelValue == .you })
        XCTAssertTrue(youTurn.text.contains("transcribed speech"), "You channel must be transcribed, not left blank")
        let remoteTurns = turns.filter { $0.channelValue == .remote }
        XCTAssertEqual(remoteTurns.count, 2)
        XCTAssertTrue(remoteTurns.allSatisfy { !$0.text.isEmpty }, "Remote diarized segments must carry transcript text")
        XCTAssertTrue(remoteTurns.allSatisfy { $0.speakerName == "Speaker 2" || $0.speakerName == "Speaker 3" })
        XCTAssertEqual(turns.filter { $0.channelValue == .pause }.count, 1, "Pause markers are preserved")
        let calls = await transcriber.calls
        XCTAssertEqual(calls, 3, "One You transcription + one per diarized remote segment")

        // Transcripts and speaker names are searchable via FTS5 (summaries/exports now have text).
        XCTAssertEqual(try db.searchMeetings(query: "transcribed").map(\.meeting.id), ["m-1"])
        XCTAssertEqual(try db.searchMeetings(query: "Speaker").map(\.meeting.id), ["m-1"])
    }

    actor FakeMarkerTranscriber: DictationTranscribing {
        private(set) var calls = 0
        func transcribe(samples: [Float]) async throws -> String {
            calls += 1
            return "marker \(Int(samples.first ?? 0))"
        }
    }

    func testPostMeetingInterleavesYouAndDiarizedRemoteTurnsChronologically() async throws {
        let db = try makeDatabase()
        _ = try db.insertMeeting(Meeting(id: "m-mix", title: "Mixed call", platform: .zoom, startedAt: 0, endedAt: 8000, status: .completed))
        // Live draft turns: You speaks in two windows separated by remote speakers.
        try db.insertTurn(Turn(id: "you-early", meetingID: "m-mix", channel: .you, speakerName: "You", startMs: 0, endMs: 1500, text: ""))
        try db.insertTurn(Turn(id: "you-late", meetingID: "m-mix", channel: .you, speakerName: "You", startMs: 5000, endMs: 6500, text: ""))
        try db.insertTurn(Turn(id: "remote-draft", meetingID: "m-mix", channel: .remote, speakerName: "Remote", startMs: 0, endMs: 8000, text: ""))
        try db.saveVoiceprint(voiceprint("vp-priya", "Priya Patel", [1, 0]))

        let segments = [
            DiarizedSegment(clusterID: "cid-a", startMs: 1500, endMs: 3400, embedding: [1, 0]),
            DiarizedSegment(clusterID: "cid-b", startMs: 3500, endMs: 4900, embedding: [0, 1])
        ]
        // 8 seconds at 16 kHz; each window carries a distinct first-sample marker.
        var samples = [Float](repeating: 0, count: 8_000 * 16)
        let windows: [(startMs: Int, endMs: Int, value: Float)] = [
            (0, 1500, 1),
            (1500, 3400, 2),
            (3400, 5000, 3),
            (5000, 6500, 4)
        ]
        for (startMs, endMs, value) in windows {
            for index in (startMs * 16)..<(endMs * 16) { samples[index] = value }
        }

        let transcriber = FakeMarkerTranscriber()
        let post = PostMeetingDiarizer(database: db, diarizer: FakeDiarizer(segments: segments), transcriber: transcriber)
        let applied = await post.processMeeting(meetingID: "m-mix", remoteSamples: samples, youSamples: samples)
        XCTAssertTrue(applied)

        let turns = try db.turns(meetingID: "m-mix")
        XCTAssertEqual(turns.map(\.startMs), [0, 1500, 3500, 5000], "Turns must be chronological across You and remote speakers")
        XCTAssertEqual(turns.map(\.speakerName), ["You", "Priya Patel", "Speaker 3", "You"])
        XCTAssertEqual(turns.map(\.channelValue), [.you, .remote, .remote, .you])
        XCTAssertEqual(turns.map(\.text), ["marker 1", "marker 2", "marker 3", "marker 4"])
        XCTAssertEqual(turns.map(\.id), ["you-early", "m-mix-seg-0-cid-a", "m-mix-seg-1-cid-b", "you-late"])
        let calls = await transcriber.calls
        XCTAssertEqual(calls, 4, "One transcription per You window and diarized remote segment")
    }

    func testDiarizedTranscriptsAreStoredForMultipleMeetings() async throws {
        let db = try makeDatabase()
        for id in ["m-first", "m-second"] {
            _ = try db.insertMeeting(Meeting(id: id, title: "Call \(id)", platform: .zoom, startedAt: 0, endedAt: 6000, status: .completed))
            try db.insertTurn(Turn(id: "\(id)-r-draft", meetingID: id, channel: .remote, speakerName: "Remote", startMs: 0, endMs: 6000, text: ""))
        }
        let segments = [
            DiarizedSegment(clusterID: "cid-a", startMs: 0, endMs: 2900, embedding: [1, 0]),
            DiarizedSegment(clusterID: "cid-b", startMs: 3000, endMs: 5900, embedding: [0, 1])
        ]
        let post = PostMeetingDiarizer(database: db, diarizer: FakeDiarizer(segments: segments), transcriber: FakeSegmentTranscriber())
        let samples = [Float](repeating: 0.2, count: 96_000)
        let first = await post.processMeeting(meetingID: "m-first", remoteSamples: samples, youSamples: [])
        let second = await post.processMeeting(meetingID: "m-second", remoteSamples: samples, youSamples: [])
        XCTAssertTrue(first)
        XCTAssertTrue(second, "Second diarized meeting must also persist (turn ids are globally unique)")
        XCTAssertTrue(try db.turns(meetingID: "m-first").allSatisfy { $0.channelValue != .remote || !$0.text.isEmpty })
        XCTAssertTrue(try db.turns(meetingID: "m-second").allSatisfy { $0.channelValue != .remote || !$0.text.isEmpty })
        XCTAssertEqual(try db.searchMeetings(query: "transcribed").map(\.meeting.id).sorted(), ["m-first", "m-second"])
    }

    func testPostMeetingTranscribesWithoutDiarizerAsFallback() async throws {
        let db = try makeDatabase()
        _ = try db.insertMeeting(Meeting(id: "m-1", title: "Light install call", platform: .zoom, startedAt: 0, endedAt: 6000, status: .completed))
        try db.insertTurn(Turn(id: "u1", meetingID: "m-1", channel: .you, speakerName: "You", startMs: 0, endMs: 1000, text: ""))
        try db.insertTurn(Turn(id: "r1", meetingID: "m-1", channel: .remote, speakerName: "Remote", startMs: 0, endMs: 6000, text: ""))
        let transcriber = FakeSegmentTranscriber()
        let post = PostMeetingDiarizer(database: db, diarizer: nil, transcriber: transcriber)
        let samples = [Float](repeating: 0.1, count: 96_000)
        let applied = await post.processMeeting(meetingID: "m-1", remoteSamples: samples, youSamples: samples)
        XCTAssertTrue(applied)
        let turns = try db.turns(meetingID: "m-1")
        XCTAssertTrue(turns.first { $0.channelValue == .you }?.text.isEmpty == false)
        XCTAssertTrue(turns.first { $0.channelValue == .remote }?.text.isEmpty == false)
        XCTAssertEqual(turns.first { $0.channelValue == .remote }?.speakerName, "Speaker 2")
        XCTAssertEqual(try db.searchMeetings(query: "transcribed").map(\.meeting.id), ["m-1"])
    }

    func testRoomDiarizationReRunsOnMicAudioAndPreservesRemoteTurns() async throws {
        let db = try makeDatabase()
        _ = try db.insertMeeting(Meeting(id: "m-1", title: "Room call", platform: .manual, startedAt: 0, endedAt: 6000, status: .completed, roomDiarize: true))
        try db.insertTurn(Turn(id: "u1", meetingID: "m-1", channel: .you, speakerName: "You", startMs: 0, endMs: 2000, text: "Me"))
        try db.insertTurn(Turn(id: "u2", meetingID: "m-1", channel: .you, speakerName: "You", startMs: 2000, endMs: 4000, text: "Colleague in room"))
        try db.insertTurn(Turn(id: "r1", meetingID: "m-1", channel: .remote, clusterID: "cid-a", speakerName: "Priya Patel", startMs: 0, endMs: 3000, text: "Remote"))

        // mic-A is dominant (2200 ms > 1500 ms) and carries the device owner ("You").
        let micSegments = [
            DiarizedSegment(clusterID: "mic-A", startMs: 0, endMs: 2200, embedding: [1, 0]),
            DiarizedSegment(clusterID: "mic-B", startMs: 2500, endMs: 4000, embedding: [0, 1])
        ]
        let post = PostMeetingDiarizer(database: db, diarizer: FakeDiarizer(segments: micSegments))
        let applied = await post.applyRoomDiarization(meetingID: "m-1", micSamples: [0.1, 0.2])
        XCTAssertTrue(applied)

        let turns = try db.turns(meetingID: "m-1")
        let micTurns = turns.filter { $0.channelValue == .you }
        XCTAssertEqual(micTurns.first { $0.id == "u1" }?.speakerName, "You")
        XCTAssertEqual(micTurns.first { $0.id == "u2" }?.speakerName, "Room Speaker 2")
        XCTAssertEqual(micTurns.first { $0.id == "u2" }?.clusterID, "mic-B")
        XCTAssertEqual(turns.first { $0.id == "r1" }?.speakerName, "Priya Patel", "Remote turns preserved")
        // Toggling room diarization persists the meeting flag.
        try db.setRoomDiarize(meetingID: "m-1", enabled: false)
        XCTAssertEqual(try db.meeting(id: "m-1")?.roomDiarize, false)
        let emptyMicResult = await post.applyRoomDiarization(meetingID: "m-1", micSamples: [])
        XCTAssertFalse(emptyMicResult)
    }

    func testFluidAudioDiarizerModelPresenceGuard() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openwispr-diarizer-models-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let modelsRoot = root.appendingPathComponent("models", isDirectory: true)
        XCTAssertFalse(FluidAudioDiarizer.modelsInstalled(modelsRoot: modelsRoot))
        let dir = FluidAudioDiarizer.modelDirectory(modelsRoot: modelsRoot)
        for relative in [
            "pyannote_segmentation.mlmodelc/coremldata.bin",
            "wespeaker_v2.mlmodelc/coremldata.bin"
        ] {
            let url = dir.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: url)
        }
        XCTAssertTrue(FluidAudioDiarizer.modelsInstalled(modelsRoot: modelsRoot))
    }

    func testADraftSurvivesWhereItsAudioIsDamaged() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let db = try DatabaseManager(url: url)
        defer { try? db.close() }
        try db.insertMeeting(Meeting(id: "m", title: "Damaged", platform: .zoom, startedAt: 0, status: .finalizing))
        for (index, text) in ["one", "two", "three"].enumerated() {
            try db.insertTurn(Turn(meetingID: "m", channel: .remote, speakerName: "Remote", startMs: Int64(index) * 1000, endMs: Int64(index + 1) * 1000, text: text))
        }
        let heard = [Float](repeating: 0.5, count: 16_000)
        let segments = [Int64(0), 2_000].map { DiarizedSegment(clusterID: "a", startMs: $0, endMs: $0 + 1000, embedding: [1, 0]) }
        let post = PostMeetingDiarizer(database: db, diarizer: FakeDiarizer(segments: segments), transcriber: FixedTranscriber(text: "new"))
        _ = await post.processMeeting(meetingID: "m", remoteSamples: heard + [Float](repeating: 0, count: 16_000) + heard)
        XCTAssertEqual(try db.turns(meetingID: "m").map(\.text), ["new", "two", "new"])
    }
}
