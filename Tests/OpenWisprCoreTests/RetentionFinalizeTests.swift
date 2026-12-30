import XCTest
@testable import OpenWisprCore

final class RetentionFinalizeTests: XCTestCase {
    private var tempDirectories: [URL] = []

    override func tearDownWithError() throws {
        for directory in tempDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        tempDirectories.removeAll()
        try super.tearDownWithError()
    }

    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("openwispr-retention-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        tempDirectories.append(url)
        return url
    }

    private func makeController(
        database: DatabaseManager,
        root: URL,
        now: @escaping @Sendable () -> Int64
    ) -> MeetingCaptureController {
        MeetingCaptureController(
            database: database,
            dataRoot: root,
            clock: now,
            diskProvider: FixedDiskSpace()
        )
    }

    private func seedAudioFile(for meeting: Meeting, root: URL) throws -> URL {
        let directory: URL
        if let audioDir = meeting.audioDir {
            directory = URL(fileURLWithPath: audioDir, isDirectory: true)
        } else {
            directory = root
                .appendingPathComponent("audio", isDirectory: true)
                .appendingPathComponent(meeting.id, isDirectory: true)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("you-00001.caf")
        try Data(repeating: 1, count: 64).write(to: file)
        return file
    }

    func testFinalizingMeetingSurvivesPurgeUntilTranscriptSaved() throws {
        let root = try makeRoot()
        let database = try DatabaseManager(url: root.appendingPathComponent("db.sqlite"))
        defer { try? database.close() }
        let controller = makeController(database: database, root: root, now: { 1_000 })
        controller.setDraftTranscriber(StubTranscriber())

        let meeting = try controller.startMeeting(
            platform: .googleMeet,
            title: "Design review",
            atMs: 1_000
        )
        let audioFile = try seedAudioFile(for: meeting, root: root)
        let stopped = try XCTUnwrap(controller.stopMeeting(reason: .userStopped, atMs: 5_000))
        XCTAssertEqual(stopped.statusValue, .finalizing)
        XCTAssertEqual(stopped.endedAt, 5_000)

        let retention = AudioRetentionService(database: database, dataRoot: root)
        XCTAssertEqual(retention.purgeExpiredAudio(now: 6_000, policy: .immediate), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioFile.path))
        XCTAssertNil(try database.meeting(id: meeting.id)?.audioDeletedAt)

        var transcriptError: Error?
        do {
            try database.replaceTurns(
                meetingID: meeting.id,
                with: [
                    Turn(
                        meetingID: meeting.id,
                        channel: .you,
                        speakerName: "You",
                        startMs: 0,
                        endMs: 2_000,
                        text: "final transcript"
                    )
                ]
            )
        } catch {
            transcriptError = error
        }
        XCTAssertNil(transcriptError)
        let completed = try XCTUnwrap(
            controller.completeFinalization(meetingID: meeting.id, atMs: 6_500)
        )
        XCTAssertEqual(completed.statusValue, .completed)

        XCTAssertEqual(retention.purgeExpiredAudio(now: 7_000, policy: .immediate), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioFile.path))
        XCTAssertNotNil(try database.meeting(id: meeting.id)?.audioDeletedAt)
    }

    func testAudioOfAMeetingWithoutATranscriptIsKept() throws {
        let root = try makeRoot()
        let database = try DatabaseManager(url: root.appendingPathComponent("db.sqlite"))
        defer { try? database.close() }
        let controller = makeController(database: database, root: root, now: { 1_000 })
        let meeting = try controller.startMeeting(platform: .googleMeet, title: "Before the models", atMs: 1_000)
        let audioFile = try seedAudioFile(for: meeting, root: root)
        let stopped = try XCTUnwrap(controller.stopMeeting(reason: .userStopped, atMs: 5_000))
        XCTAssertEqual(stopped.statusValue, .completed, "No model, so nothing is left to finish")
        // Blank text is not a transcript.
        try database.insertTurn(Turn(meetingID: meeting.id, channel: .you, speakerName: "You", startMs: 0, endMs: 1, text: " \n"))

        let retention = AudioRetentionService(database: database, dataRoot: root)
        XCTAssertEqual(retention.purgeExpiredAudio(now: 6_000, policy: .immediate), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioFile.path), "The recording is the only copy")
        XCTAssertNil(try database.meeting(id: meeting.id)?.audioDeletedAt)
    }

    func testAudioIsKeptWhenEveryTranscriptionFailed() async throws {
        struct Failing: DictationTranscribing {
            func transcribe(samples: [Float]) async throws -> String { throw URLError(.cannotOpenFile) }
        }
        let root = try makeRoot()
        let database = try DatabaseManager(url: root.appendingPathComponent("db.sqlite"))
        defer { try? database.close() }
        let controller = makeController(database: database, root: root, now: { 1_000 })
        controller.setPostMeetingFinalizationRequired(true)
        let meeting = try controller.startMeeting(platform: .zoom, title: "Call", atMs: 1_000)
        let audioFile = try seedAudioFile(for: meeting, root: root)
        controller.stopMeeting(atMs: 5_000)
        let post = PostMeetingDiarizer(database: database, diarizer: nil, transcriber: Failing())
        _ = await post.processMeeting(meetingID: meeting.id, remoteSamples: [Float](repeating: 0.1, count: 16_000))
        _ = try controller.completeFinalization(meetingID: meeting.id)

        let retention = AudioRetentionService(database: database, dataRoot: root)
        XCTAssertEqual(retention.purgeExpiredAudio(now: 6_000, policy: .immediate), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioFile.path))
    }

    func testAudioIsDeletedAfterTheHomeFolderWasRenamed() throws {
        let root = try makeRoot()
        let database = try DatabaseManager(url: root.appendingPathComponent("db.sqlite"))
        defer { try? database.close() }
        let audioRoot = root.appendingPathComponent("audio", isDirectory: true)
        for id in ["m1", "m2"] {
            let directory = audioRoot.appendingPathComponent(id, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 16).write(to: directory.appendingPathComponent("you-00001.caf"))
            _ = try database.insertMeeting(Meeting(id: id, title: id, platform: .zoom, startedAt: 1, endedAt: 2, status: .completed, audioDir: "/Users/olduser/OpenWispr/audio/\(id)"))
            try database.insertTurn(Turn(id: "t-\(id)", meetingID: id, channel: .you, speakerName: "You", startMs: 0, endMs: 1, text: "words"))
        }
        try database.deleteMeeting(id: "m2", audioRootDirectory: audioRoot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioRoot.appendingPathComponent("m2").path))
        XCTAssertEqual(AudioRetentionService(database: database, dataRoot: root).purgeExpiredAudio(policy: .immediate), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioRoot.appendingPathComponent("m1").path))
        // An id that is not a plain folder name never becomes a path.
        for id in ["", ".", "..", "../m1", "a/b"] {
            XCTAssertNil(Meeting(id: id, title: "", platform: .zoom, startedAt: 0).audioDirectory(in: audioRoot))
        }
    }

    func testStartupRecoveryResumesPendingFinalization() throws {
        let root = try makeRoot()
        let database = try DatabaseManager(url: root.appendingPathComponent("db.sqlite"))
        defer { try? database.close() }
        let firstLaunch = makeController(database: database, root: root, now: { 1_000 })
        firstLaunch.setDraftTranscriber(StubTranscriber())

        let meeting = try firstLaunch.startMeeting(
            platform: .googleMeet,
            title: "Recovered standup",
            atMs: 1_000
        )
        let audioFile = try seedAudioFile(for: meeting, root: root)
        _ = try XCTUnwrap(firstLaunch.stopMeeting(reason: .userStopped, atMs: 2_000))
        XCTAssertEqual(try database.meeting(id: meeting.id)?.statusValue, .finalizing)

        let retention = AudioRetentionService(database: database, dataRoot: root)
        XCTAssertEqual(retention.purgeExpiredAudio(now: 2_500, policy: .immediate), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioFile.path))

        // Simulate a fresh launch: pending finalization must be picked up by startup recovery.
        let relaunched = makeController(database: database, root: root, now: { 3_000 })
        var finalizedIDs: [String] = []
        var transcriptError: Error?
        let resumed = try relaunched.resumePendingFinalizations { meetingID in
            finalizedIDs.append(meetingID)
            do {
                try database.replaceTurns(
                    meetingID: meetingID,
                    with: [
                        Turn(
                            meetingID: meetingID,
                            channel: .you,
                            speakerName: "You",
                            startMs: 0,
                            endMs: 1_000,
                            text: "resumed transcript"
                        )
                    ]
                )
                _ = try relaunched.completeFinalization(meetingID: meetingID, atMs: 3_500)
            } catch {
                transcriptError = error
            }
        }
        XCTAssertEqual(resumed, [meeting.id])
        XCTAssertEqual(finalizedIDs, [meeting.id])
        XCTAssertNil(transcriptError)
        XCTAssertEqual(try database.meeting(id: meeting.id)?.statusValue, .completed)

        XCTAssertEqual(retention.purgeExpiredAudio(now: 4_000, policy: .immediate), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioFile.path))
        XCTAssertNotNil(try database.meeting(id: meeting.id)?.audioDeletedAt)
    }
}

private struct StubTranscriber: DictationTranscribing {
    func transcribe(samples: [Float]) async throws -> String {
        "stub transcript"
    }
}

private struct FixedDiskSpace: DiskSpaceProviding {
    func availableBytes(at url: URL) -> Int64 {
        10_000_000_000
    }
}
