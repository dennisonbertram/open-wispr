import AVFoundation
import XCTest
import os
@testable import OpenWisprCore

// MARK: - Helpers

final class MutableDiskSpace: DiskSpaceProviding, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<Int64>(initialState: 0)
    var bytes: Int64 {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }

    init(bytes: Int64) {
        lock.withLock { $0 = bytes }
    }

    func availableBytes(at url: URL) -> Int64 { bytes }
}

final class ClockBox: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<Int64>(initialState: 0)
    var now: Int64 {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }

    init(now: Int64 = 0) {
        lock.withLock { $0 = now }
    }
}

final class EventRecorder: @unchecked Sendable {
    private let storage = OSAllocatedUnfairLock<[MeetingCaptureEvent]>(initialState: [])

    var events: [MeetingCaptureEvent] { storage.withLock { $0 } }
    var handler: @Sendable (MeetingCaptureEvent) -> Void {
        { [storage] event in storage.withLock { $0.append(event) } }
    }

    func contains(_ event: MeetingCaptureEvent) -> Bool {
        events.contains(event)
    }
}

final class MeetingCaptureTests: XCTestCase {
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
            .appendingPathComponent("openwispr-meeting-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        tempDirectories.append(url)
        return url
    }

    private func makeDatabase(in root: URL) throws -> DatabaseManager {
        try DatabaseManager(url: root.appendingPathComponent("openwispr.sqlite"))
    }

    private func makeController(
        database: DatabaseManager,
        root: URL,
        clock: ClockBox,
        disk: MutableDiskSpace
    ) -> MeetingCaptureController {
        MeetingCaptureController(
            database: database,
            dataRoot: root,
            clock: { clock.now },
            diskProvider: disk
        )
    }

    /// Deterministic non-silent test samples.
    private func tone(_ count: Int, amplitude: Float = 0.25) -> [Float] {
        (0..<count).map { index in
            amplitude * Float(sin(2.0 * Double.pi * 440.0 * Double(index) / 16_000.0))
        }
    }

    // MARK: - CAF writer / chunk store

    func testCAFWriterProducesReadable16kMonoCAFAndChunksRotate() throws {
        let root = try makeTempDirectory()
        let fileURL = root.appendingPathComponent("sample.caf")
        let writer = try CAFWriter(url: fileURL)
        let samples = tone(1600)
        try writer.append(samples)
        XCTAssertEqual(writer.framesWritten, 1600)
        XCTAssertEqual(writer.bytesWritten, 3200)
        XCTAssertEqual(writer.durationMs, 100)
        try writer.close()

        // Header sanity + AVAudioFile can open the CAF container.
        let data = try Data(contentsOf: fileURL)
        XCTAssertEqual(String(decoding: data.prefix(4), as: UTF8.self), "caff")
        let audioFile = try AVAudioFile(forReading: fileURL)
        XCTAssertEqual(audioFile.fileFormat.sampleRate, 16_000, accuracy: 0.1)
        XCTAssertEqual(audioFile.fileFormat.channelCount, 1)
        XCTAssertEqual(audioFile.length, 1600)

        let decoded = try CAFWriter.readSamples(from: fileURL)
        XCTAssertEqual(decoded.count, 1600)
        for index in stride(from: 0, to: 1600, by: 97) {
            XCTAssertEqual(decoded[index], samples[index], accuracy: 0.001)
        }

        // Chunk rotation + resume numbering.
        let chunkDir = root.appendingPathComponent("chunks", isDirectory: true)
        let store = try AudioChunkStore(directory: chunkDir, rotationMs: 100)
        try store.append([0.1, 0.2], channel: .you, atMs: 0)
        try store.append([0.3, 0.4], channel: .you, atMs: 50)
        XCTAssertEqual(store.chunkFiles(for: .you).count, 1)
        try store.append([0.5, 0.6], channel: .you, atMs: 120)
        XCTAssertEqual(store.chunkFiles(for: .you).map(\.lastPathComponent), ["you-00001.caf", "you-00002.caf"])
        try store.append([0.7], channel: .remote, atMs: 120)
        XCTAssertEqual(store.chunkFiles(for: .remote).map(\.lastPathComponent), ["remote-00001.caf"])
        XCTAssertEqual(store.readSamples(channel: .you).count, 6)
        XCTAssertEqual(try store.totalFrames(for: .you), 6)
        try store.closeAll()

        let resumed = try AudioChunkStore(directory: chunkDir, rotationMs: 100)
        try resumed.append([0.9], channel: .you, atMs: 200)
        XCTAssertEqual(resumed.chunkFiles(for: .you).map(\.lastPathComponent), ["you-00001.caf", "you-00002.caf", "you-00003.caf"])
        XCTAssertEqual(resumed.readSamples(channel: .you).count, 7)
        try resumed.closeAll()
    }

    // MARK: - 5 s WAL draft-turn flush (REQ-009)

    func testDraftTurnsFlushToSQLiteEveryFiveSecondsWithAudioChunks() throws {
        let root = try makeTempDirectory()
        let db = try makeDatabase(in: root)
        let clock = ClockBox(now: 1000)
        let disk = MutableDiskSpace(bytes: 20_000_000_000)
        let controller = makeController(database: db, root: root, clock: clock, disk: disk)
        let recorder = EventRecorder()
        controller.setEventHandler(recorder.handler)

        let meeting = try controller.startMeeting(platform: .zoom, title: "Sprint planning")
        XCTAssertTrue(controller.isRecording)
        XCTAssertEqual(controller.state, .recording(meetingID: meeting.id))
        XCTAssertEqual(try db.meeting(id: meeting.id)?.statusValue, .recording)
        XCTAssertTrue(recorder.contains(.started(meetingID: meeting.id)))

        // Before 5 s nothing is committed as a draft turn.
        controller.appendYou([0.5, 0.4], atMs: 1500)
        controller.appendRemote([0.2, 0.2], atMs: 1500)
        XCTAssertTrue(try db.turns(meetingID: meeting.id).isEmpty)

        // At 6.5 s (5.5 s elapsed) the window flushes both channels to SQLite WAL.
        controller.appendRemote([0.1], atMs: 6500)
        let flushed = try db.turns(meetingID: meeting.id)
        XCTAssertEqual(flushed.count, 2)
        XCTAssertEqual(Set(flushed.map(\.channelValue)), [.you, .remote])
        XCTAssertEqual(flushed.first?.startMs, 0)
        XCTAssertEqual(flushed.first?.endMs, 5500)
        XCTAssertEqual(flushed.first(where: { $0.channelValue == .you })?.speakerName, "You")
        XCTAssertEqual(flushed.first(where: { $0.channelValue == .remote })?.speakerName, "Remote")
        XCTAssertTrue(recorder.events.contains { if case .draftTurnsFlushed(2, 6500) = $0 { return true }; return false })

        // Audio chunks exist on disk incrementally.
        XCTAssertEqual(try controller.readAudio(meetingID: meeting.id, channel: .you).count, 2)
        XCTAssertEqual(try controller.readAudio(meetingID: meeting.id, channel: .remote).count, 3)

        // Stopping finalizes the meeting and closes CAF files cleanly.
        let stopped = try XCTUnwrap(controller.stopMeeting(reason: .userStopped, atMs: 8000))
        XCTAssertEqual(stopped.statusValue, .completed)
        XCTAssertEqual(stopped.endedAt, 8000)
        XCTAssertFalse(controller.isRecording)
        XCTAssertEqual(try controller.readAudio(meetingID: meeting.id, channel: .you).count, 2)
        XCTAssertEqual(try controller.readAudio(meetingID: meeting.id, channel: .remote).count, 3)
    }

    // MARK: - SIGKILL WAL + CAF recovery (TEST-014)

    func testSIGKILLRecoveryRestores42MinuteMeetingFromChunkedCAFAndWAL() throws {
        let root = try makeTempDirectory()
        let db = try makeDatabase(in: root)
        let clock = ClockBox(now: 0)
        let disk = MutableDiskSpace(bytes: 50_000_000_000)
        let durationMs: Int64 = 42 * 60 * 1000 // 2,520,000 ms

        let meetingID: String
        do {
            let controller = makeController(database: db, root: root, clock: clock, disk: disk)
            let meeting = try controller.startMeeting(platform: .zoom, title: "Design review", atMs: 0)
            meetingID = meeting.id
            // Simulate a 42-minute call in 30-second steps: audio chunks + 5 s WAL flushes.
            var timestamp: Int64 = 30_000
            while timestamp <= durationMs {
                let chunk = tone(1600, amplitude: 0.2)
                controller.appendYou(chunk, atMs: timestamp)
                controller.appendRemote(chunk, atMs: timestamp)
                timestamp += 30_000
            }
            // SIGKILL: no stopMeeting(), no closeAll(), no handleWillSleep().
        }

        // Relaunch: orphaned session is still `recording` with WAL rows and audio intact.
        let orphaned = try db.orphanedMeetings()
        XCTAssertEqual(orphaned.map(\.id), [meetingID])
        let walTurns = try db.turns(meetingID: meetingID)
        XCTAssertFalse(walTurns.isEmpty, "Draft turns must already be committed to SQLite WAL")
        XCTAssertEqual(walTurns.map(\.endMs).max(), durationMs)

        let relaunched = makeController(database: db, root: root, clock: ClockBox(now: durationMs + 60_000), disk: disk)
        let audioBeforeRecovery = try relaunched.readAudio(meetingID: meetingID, channel: .remote)
        XCTAssertEqual(audioBeforeRecovery.count, 84 * 1600, "84 chunks × 1600 frames must survive SIGKILL")
        let youAudio = try relaunched.readAudio(meetingID: meetingID, channel: .you)
        XCTAssertEqual(youAudio.count, 84 * 1600)

        let recovered = try relaunched.recoverOrphanedMeeting(meetingID: meetingID)
        XCTAssertEqual(recovered.statusValue, .completed)
        XCTAssertEqual(recovered.endedAt, durationMs)
        XCTAssertEqual(recovered.durationMs, durationMs)
        XCTAssertTrue(try db.orphanedMeetings().isEmpty)
        XCTAssertEqual(try db.turns(meetingID: meetingID).count, walTurns.count, "Recovery must not lose draft turns")
        // Audio chunks are still readable for final transcription after recovery.
        XCTAssertEqual(try relaunched.readAudio(meetingID: meetingID, channel: .remote).count, 84 * 1600)
        XCTAssertEqual(DurationFormatter.shortDuration(recovered.durationMs ?? 0), "42m")
    }

    // MARK: - ENOSPC graceful stop (REQ-009)

    func testENOSPCWarnsAt300MBAndStopsGracefullyAt100MBKeepingTranscript() throws {
        let root = try makeTempDirectory()
        let db = try makeDatabase(in: root)
        let clock = ClockBox(now: 0)
        let disk = MutableDiskSpace(bytes: 500_000_000)
        let controller = makeController(database: db, root: root, clock: clock, disk: disk)
        let recorder = EventRecorder()
        controller.setEventHandler(recorder.handler)

        let meeting = try controller.startMeeting(platform: .googleMeet, title: "Weekly sync", atMs: 0)
        XCTAssertTrue(controller.isRecording)

        // 30 s poll: 250 MB free -> warn at < 300 MB but keep recording.
        disk.bytes = 250_000_000
        controller.appendYou([0.5], atMs: 30_000)
        XCTAssertTrue(controller.isRecording)
        XCTAssertEqual(controller.diskWarning, "Low disk space: 250 MB free. Recording stops automatically below 100 MB.")
        XCTAssertTrue(recorder.events.contains { if case .lowDiskWarning(250_000_000) = $0 { return true }; return false })
        XCTAssertEqual(controller.state, .recording(meetingID: meeting.id))

        // 60 s poll: 50 MB free -> graceful stop, CAF closed, transcript intact.
        disk.bytes = 50_000_000
        controller.appendRemote([0.2], atMs: 60_000)
        XCTAssertFalse(controller.isRecording)
        XCTAssertEqual(controller.state, .stopped(meetingID: meeting.id, reason: .lowDisk(availableBytes: 50_000_000)))
        XCTAssertTrue(recorder.events.contains { if case .stoppedLowDisk(50_000_000) = $0 { return true }; return false })
        XCTAssertEqual(controller.diskWarning, "Recording stopped: only 50 MB free. Your transcript is intact.")

        let stored = try XCTUnwrap(try db.meeting(id: meeting.id))
        XCTAssertEqual(stored.statusValue, .completed)
        XCTAssertEqual(stored.endedAt, 60_000)
        let turns = try db.turns(meetingID: meeting.id)
        XCTAssertFalse(turns.isEmpty, "SQLite WAL transcript text must remain intact after ENOSPC stop")
        XCTAssertFalse(recorder.events.contains(.stoppedLowDisk(availableBytes: 100_000_000)))

        // Closed CAF files stay cleanly readable, and further audio appends are ignored without crashing.
        XCTAssertEqual(try controller.readAudio(meetingID: meeting.id, channel: .you).count, 1)
        XCTAssertEqual(try controller.readAudio(meetingID: meeting.id, channel: .remote).count, 1)
        controller.appendYou([0.4], atMs: 70_000)
        XCTAssertEqual(try controller.readAudio(meetingID: meeting.id, channel: .you).count, 1)

        // Starting with < 100 MB free stops gracefully before any audio is written.
        let lowRoot = try makeTempDirectory()
        let lowDB = try makeDatabase(in: lowRoot)
        let lowController = makeController(database: lowDB, root: lowRoot, clock: ClockBox(now: 0), disk: MutableDiskSpace(bytes: 40_000_000))
        let lowMeeting = try lowController.startMeeting(platform: .manual, title: "Low disk call", atMs: 0)
        XCTAssertFalse(lowController.isRecording)
        XCTAssertEqual(lowMeeting.statusValue, .completed)
        XCTAssertTrue(lowController.diskWarning?.contains("transcript is intact") == true)
    }

    // MARK: - Silent microphone

    func testSilentMicrophoneIsReportedButSilentCallIsNot() throws {
        let root = try makeTempDirectory()
        let db = try makeDatabase(in: root)
        let controller = makeController(database: db, root: root, clock: ClockBox(now: 0), disk: MutableDiskSpace(bytes: 20_000_000_000))
        let recorder = EventRecorder()
        controller.setEventHandler(recorder.handler)
        _ = try controller.startMeeting(platform: .googleMeet, title: "Call", atMs: 0)

        for second in 0...30 {
            controller.appendRemote([0, 0], atMs: Int64(second) * 1000)
            controller.appendYou([0.001], atMs: Int64(second) * 1000)
        }
        XCTAssertFalse(controller.microphoneIsSilent, "Nobody else speaking is normal")

        controller.appendYou([0, 0], atMs: 31_000)
        controller.appendYou([0, 0], atMs: 40_999)
        XCTAssertFalse(controller.microphoneIsSilent)
        controller.appendYou([0, 0], atMs: 41_000)
        XCTAssertTrue(controller.microphoneIsSilent)
        XCTAssertTrue(recorder.contains(.microphoneSilent))
        controller.appendYou([0.1], atMs: 42_000)
        XCTAssertFalse(controller.microphoneIsSilent)
        XCTAssertTrue(recorder.contains(.microphoneHeard))

        // Private dictation takes the microphone away for a while.
        controller.appendYou([0, 0], atMs: 43_000)
        controller.beginPrivateDictation(atMs: 43_100)
        controller.endPrivateDictation(atMs: 60_000)
        controller.appendYou([0, 0], atMs: 60_100)
        XCTAssertFalse(controller.microphoneIsSilent)
    }

    func testMicrophoneWithManyChannelsIsNotSilent() throws {
        let mono = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        for channels in [1, 2, 3, 9] as [AVAudioChannelCount] {
            let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels))
            let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false, channelLayout: layout)
            let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
            input.frameLength = 4800
            // Only on the last channel, like a microphone in the last socket of an audio interface.
            for channel in 0..<Int(channels) {
                for frame in 0..<4800 { input.floatChannelData![channel][frame] = channel == Int(channels) - 1 ? sin(Float(frame) / 20) * 0.5 : 0 }
            }
            let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 4800))
            let converter = try XCTUnwrap(AVAudioConverter(from: format.oneChannel, to: mono))
            nonisolated(unsafe) var next: AVAudioPCMBuffer? = input.oneChannel(voiceProcessed: false)
            converter.convert(to: output, error: nil) { _, status in
                defer { next = nil }
                status.pointee = next == nil ? .noDataNow : .haveData
                return next
            }
            let peak = (0..<Int(output.frameLength)).map { abs(output.floatChannelData![0][$0]) }.max() ?? 0
            XCTAssertGreaterThan(peak, 0.4 / Float(channels), "\(channels) channels")
            if channels > 1 {
                let first = input.oneChannel(voiceProcessed: true)
                withExtendedLifetime(first) {
                    XCTAssertEqual(first.floatChannelData![0][100], 0, "Voice processing: only the first")
                }
            }
        }
    }

    // MARK: - Mid-meeting private fn dictation (REQ-010 / D-06)

    func testMidMeetingPrivateDictationMutesYouAndLogsPauseMarkerWithoutPrivateWords() throws {
        let root = try makeTempDirectory()
        let db = try makeDatabase(in: root)
        let controller = makeController(database: db, root: root, clock: ClockBox(now: 0), disk: MutableDiskSpace(bytes: 20_000_000_000))
        let recorder = EventRecorder()
        controller.setEventHandler(recorder.handler)

        let meeting = try controller.startMeeting(platform: .googleMeet, title: "Standup", atMs: 0)
        controller.appendYou([0.5, 0.5], atMs: 1000)
        controller.appendRemote([0.2], atMs: 1000)

        // User holds fn for 4 seconds: meeting You channel is muted, Remote continues.
        controller.beginPrivateDictation(atMs: 5000)
        XCTAssertTrue(controller.isMicMutedForPrivateDictation)
        XCTAssertTrue(recorder.contains(.privateDictationBegan(atMs: 5000)))
        controller.appendYou([0.9, 0.9, 0.9], atMs: 6000) // private words -> replaced by silence
        controller.appendRemote([0.3], atMs: 7000) // remote keeps recording
        let youAfterMute = try controller.readAudio(meetingID: meeting.id, channel: .you)
        XCTAssertEqual(youAfterMute.count, 5, "Muted frames become silence so the CAF timeline stays aligned")
        XCTAssertEqual(youAfterMute[0], 0.5, accuracy: 0.001)
        XCTAssertEqual(youAfterMute[1], 0.5, accuracy: 0.001)
        XCTAssertTrue(youAfterMute.suffix(3).allSatisfy { abs($0) < 0.001 }, "Private audio must not enter the meeting You channel")
        controller.endPrivateDictation(atMs: 9000)
        XCTAssertFalse(controller.isMicMutedForPrivateDictation)
        XCTAssertTrue(recorder.events.contains { if case .privateDictationEnded(4000, true) = $0 { return true }; return false })

        let turns = try db.turns(meetingID: meeting.id)
        let pauseTurns = turns.filter { $0.channelValue == .pause }
        XCTAssertEqual(pauseTurns.count, 1)
        XCTAssertEqual(pauseTurns.first?.text, "[Dictation pause — 4s]")
        XCTAssertEqual(pauseTurns.first?.speakerName, "You")
        XCTAssertEqual(pauseTurns.first?.startMs, 5000)
        XCTAssertEqual(pauseTurns.first?.endMs, 9000)
        XCTAssertFalse(turns.contains { $0.text.contains("private") || $0.text.contains("pings") }, "Private words never reach the transcript")
        XCTAssertEqual(try controller.readAudio(meetingID: meeting.id, channel: .remote).count, 2, "Remote capture continues uninterrupted")

        // Accidental < 400 ms tap resumes immediately without a pause marker.
        controller.beginPrivateDictation(atMs: 10_000)
        controller.appendYou([0.8], atMs: 10_200)
        controller.endPrivateDictation(atMs: 10_300)
        XCTAssertFalse(controller.isMicMutedForPrivateDictation)
        XCTAssertEqual(try db.turns(meetingID: meeting.id).filter { $0.channelValue == .pause }.count, 1)
        let youAfterShortTap = try controller.readAudio(meetingID: meeting.id, channel: .you)
        XCTAssertEqual(youAfterShortTap.count, 6)
        XCTAssertEqual(youAfterShortTap.last ?? 1, 0, accuracy: 0.001)
        XCTAssertTrue(recorder.events.contains { if case .privateDictationEnded(300, false) = $0 { return true }; return false })

        // Mic resumes feeding the You channel afterwards.
        controller.appendYou([0.6], atMs: 11_000)
        let youAfterResume = try controller.readAudio(meetingID: meeting.id, channel: .you)
        XCTAssertEqual(youAfterResume.count, 2 + 6_000 * 16, "Silence fills the time since the first dictation began")
        XCTAssertEqual(youAfterResume.last ?? 0, 0.6, accuracy: 0.01)

        // 2.4 s pause rounds to 2 s in the marker text.
        controller.beginPrivateDictation(atMs: 12_000)
        controller.endPrivateDictation(atMs: 14_400)
        let pauseTexts = try db.turns(meetingID: meeting.id).filter { $0.channelValue == .pause }.compactMap(\.text)
        XCTAssertEqual(pauseTexts.last, "[Dictation pause — 2s]")
        XCTAssertEqual(MeetingCaptureController.pauseMarkerText(seconds: 4), "[Dictation pause — 4s]")
    }

    // MARK: - Sleep / wake (REQ-009)

    func testSleepMarksInterruptedAndResumeContinuesSameChunks() throws {
        let root = try makeTempDirectory()
        let db = try makeDatabase(in: root)
        let controller = makeController(database: db, root: root, clock: ClockBox(now: 0), disk: MutableDiskSpace(bytes: 20_000_000_000))
        let recorder = EventRecorder()
        controller.setEventHandler(recorder.handler)

        let meeting = try controller.startMeeting(platform: .zoom, title: "Night call", atMs: 0)
        controller.appendYou([0.1, 0.2], atMs: 1000)
        controller.appendRemote([0.3], atMs: 1000)

        let interrupted = try XCTUnwrap(controller.handleWillSleep(atMs: 6000))
        XCTAssertEqual(interrupted.statusValue, .interrupted)
        XCTAssertNil(interrupted.endedAt)
        XCTAssertEqual(controller.state, .interrupted(meetingID: meeting.id))
        XCTAssertTrue(recorder.contains(.interruptedForSleep))
        XCTAssertEqual(try db.orphanedMeetings().map(\.id), [meeting.id])

        let resumed = try controller.resumeInterruptedMeeting(meetingID: meeting.id, atMs: 20_000)
        XCTAssertEqual(resumed.statusValue, .recording)
        XCTAssertTrue(controller.isRecording)
        controller.appendYou([0.4, 0.5], atMs: 21_000)
        controller.appendRemote([0.6], atMs: 21_000)
        let finished = try XCTUnwrap(controller.stopMeeting(reason: .userStopped, atMs: 26_000))
        XCTAssertEqual(finished.statusValue, .completed)
        XCTAssertEqual(finished.endedAt, 26_000)
        // The passages before the sleep end at 6 s, so the audio after it begins there.
        let you = try controller.readAudio(meetingID: meeting.id, channel: .you)
        XCTAssertEqual(you.count, 6 * 16_000 + 2)
        for (index, value) in [(0, 0.1), (1, 0.2), (96_000, 0.4), (96_001, 0.5)] as [(Int, Float)] {
            XCTAssertEqual(you[index], value, accuracy: 0.001, "Both pre-sleep and post-wake audio are kept")
        }
        let remote = try controller.readAudio(meetingID: meeting.id, channel: .remote)
        XCTAssertEqual(remote.count, 6 * 16_000 + 1)
        XCTAssertEqual(remote[96_000], 0.6, accuracy: 0.001)
        let youFiles = AudioChunkStore.chunkFiles(in: root.appendingPathComponent("audio/\(meeting.id)"), channel: .you)
        XCTAssertGreaterThanOrEqual(youFiles.count, 2, "Resume must continue chunk numbering without overwriting")
        let uniqueNames = Set(youFiles.map(\.lastPathComponent))
        XCTAssertEqual(uniqueNames.count, youFiles.count)
    }

    // MARK: - Meeting auto-detection (REQ-007 / TEST-006)

    func testResolverZeroFalsePositivesOnOutputOnlyMediaAndSelfIgnored() {
        // YouTube in Chrome + Spotify: output only, never running input.
        let youtubeAndSpotify = [
            AudioProcessSnapshot(pid: 100, audioObjectID: 1, bundleID: "com.google.Chrome", name: "Google Chrome", isRunningInput: false, isRunningOutput: true),
            AudioProcessSnapshot(pid: 200, audioObjectID: 2, bundleID: "com.spotify.client", name: "Spotify", isRunningInput: false, isRunningOutput: true)
        ]
        XCTAssertNil(MeetingCandidateResolver.resolve(processes: youtubeAndSpotify, browserTab: .nonMeeting(url: "https://youtube.com/watch?v=1", title: "YouTube")))

        // Even if Spotify somehow holds input, the media deny list excludes it.
        let spotifyInput = [AudioProcessSnapshot(pid: 200, audioObjectID: 2, bundleID: "com.spotify.client", name: "Spotify", isRunningInput: true, isRunningOutput: true)]
        XCTAssertNil(MeetingCandidateResolver.resolve(processes: spotifyInput))

        // OpenWispr's own PID is always excluded.
        let selfProcess = [AudioProcessSnapshot(pid: 999, audioObjectID: 3, bundleID: "com.openwispr.app", name: "OpenWispr", isRunningInput: true)]
        XCTAssertNil(MeetingCandidateResolver.resolve(processes: selfProcess, selfPID: 999))

        // Ignored apps never trigger.
        let zoom = [AudioProcessSnapshot(pid: 300, audioObjectID: 4, bundleID: "us.zoom.xos", name: "zoom.us", isRunningInput: true)]
        XCTAssertNil(MeetingCandidateResolver.resolve(processes: zoom, ignoredBundleIDs: ["us.zoom.xos"]))
    }

    func testResolverDetectsZoomCptHostSlackHelperAndBrowserMeet() {
        // Zoom helper CptHost resolves to the Zoom root bundle ID.
        let zoomProcesses = [
            AudioProcessSnapshot(pid: 100, audioObjectID: 1, bundleID: "us.zoom.xos", name: "zoom.us", isRunningInput: false, isRunningOutput: true),
            AudioProcessSnapshot(pid: 200, audioObjectID: 2, bundleID: "us.zoom.xos.Helper", name: "CptHost", isRunningInput: true, isRunningOutput: false, parentPID: 100)
        ]
        let zoomCandidate = MeetingCandidateResolver.resolve(processes: zoomProcesses, calendarTitle: "Design review")
        XCTAssertEqual(zoomCandidate?.platform, .zoom)
        XCTAssertEqual(zoomCandidate?.bundleID, "us.zoom.xos")
        XCTAssertEqual(zoomCandidate?.title, "Design review")
        XCTAssertEqual(zoomCandidate?.processIDs, [200])
        XCTAssertEqual(zoomCandidate?.processObjectIDs, [2])

        // Zoom helper by process name alone (no matching bundle ID).
        let namedHelper = [AudioProcessSnapshot(pid: 201, audioObjectID: 3, bundleID: nil, name: "CptHost", isRunningInput: true)]
        XCTAssertEqual(MeetingCandidateResolver.resolve(processes: namedHelper)?.platform, .zoom)

        // Slack Huddle helper.
        let slackProcesses = [
            AudioProcessSnapshot(pid: 300, audioObjectID: 4, bundleID: "com.tinyspeck.slackmacgap", name: "Slack", isRunningInput: false, isRunningOutput: true),
            AudioProcessSnapshot(pid: 301, audioObjectID: 5, bundleID: "com.tinyspeck.slackmacgap.helper", name: "Slack Helper", isRunningInput: true, parentPID: 300)
        ]
        let slackCandidate = MeetingCandidateResolver.resolve(processes: slackProcesses)
        XCTAssertEqual(slackCandidate?.platform, .slackHuddle)
        XCTAssertEqual(slackCandidate?.bundleID, "com.tinyspeck.slackmacgap")
        XCTAssertEqual(slackCandidate?.processIDs, [301])

        // Browser helper with Google Meet tab verified by AppleScript.
        let chromeProcesses = [
            AudioProcessSnapshot(pid: 400, audioObjectID: 6, bundleID: "com.google.Chrome", name: "Google Chrome", isRunningInput: false, isRunningOutput: true),
            AudioProcessSnapshot(pid: 401, audioObjectID: 7, bundleID: "com.google.Chrome.helper", name: "Google Chrome Helper", isRunningInput: true, parentPID: 400)
        ]
        let meetCandidate = MeetingCandidateResolver.resolve(
            processes: chromeProcesses,
            browserTab: .meetURL(url: "https://meet.google.com/abc-defg-hij", title: "Weekly sync")
        )
        XCTAssertEqual(meetCandidate?.platform, .googleMeet)
        XCTAssertEqual(meetCandidate?.bundleID, "com.google.Chrome")
        XCTAssertEqual(meetCandidate?.title, "Weekly sync")

        // Chrome on YouTube (non-meeting URL) = zero candidates.
        XCTAssertNil(MeetingCandidateResolver.resolve(processes: chromeProcesses, browserTab: .nonMeeting(url: "https://youtube.com", title: "YouTube")))

        // Automation permission declined -> graceful browser fallback candidate.
        let fallback = MeetingCandidateResolver.resolve(processes: chromeProcesses, browserTab: .unavailable)
        XCTAssertEqual(fallback?.platform, .googleMeet)
        XCTAssertEqual(fallback?.title, "Browser meeting")

        // Safari Meet detection works too.
        let safari = [AudioProcessSnapshot(pid: 500, audioObjectID: 8, bundleID: "com.apple.Safari", name: "Safari", isRunningInput: true)]
        XCTAssertEqual(MeetingCandidateResolver.resolve(processes: safari, browserTab: .meetURL(url: "https://meet.google.com/xyz", title: "Safari Meet"))?.platform, .googleMeet)

        // Safari WebKit WebContent helpers holding the Meet mic resolve to Safari.
        let webkitProcesses = [
            AudioProcessSnapshot(pid: 500, audioObjectID: 8, bundleID: "com.apple.Safari", name: "Safari", isRunningInput: false, isRunningOutput: true),
            AudioProcessSnapshot(pid: 501, audioObjectID: 9, bundleID: "com.apple.WebKit.WebContent", name: "Web Content", isRunningInput: true)
        ]
        let webkitCandidate = MeetingCandidateResolver.resolve(
            processes: webkitProcesses,
            browserTab: .meetURL(url: "https://meet.google.com/xyz", title: "Safari Meet")
        )
        XCTAssertEqual(webkitCandidate?.platform, .googleMeet)
        XCTAssertEqual(webkitCandidate?.bundleID, "com.apple.Safari")
        XCTAssertEqual(webkitCandidate?.title, "Safari Meet")

        // Unrelated app with mic input (e.g. Voice Memos) is not a meeting.
        let voiceMemos = [AudioProcessSnapshot(pid: 600, audioObjectID: 9, bundleID: "com.apple.VoiceMemos", name: "Voice Memos", isRunningInput: true)]
        XCTAssertNil(MeetingCandidateResolver.resolve(processes: voiceMemos))
    }

    func testSlackDebounce2SecondsBannerLifecycleAndInstantAutoStartAutoStop() {
        let slackInput = [AudioProcessSnapshot(pid: 301, audioObjectID: 5, bundleID: "com.tinyspeck.slackmacgap.helper", name: "Slack Helper", isRunningInput: true)]
        var engine = MeetingDetectionEngine(debounceMs: 2000, autoStopDelayMs: 15_000)

        XCTAssertTrue(engine.ingest(processes: slackInput, atMs: 0).isEmpty)
        XCTAssertTrue(engine.ingest(processes: slackInput, atMs: 1000).isEmpty)
        XCTAssertTrue(engine.ingest(processes: slackInput, atMs: 1999).isEmpty)
        let bannerDecisions = engine.ingest(processes: slackInput, atMs: 2000)
        XCTAssertEqual(bannerDecisions.count, 1)
        guard case let .showBanner(candidate) = bannerDecisions[0] else {
            return XCTFail("Expected showBanner, got \(bannerDecisions)")
        }
        XCTAssertEqual(candidate.platform, .slackHuddle)
        XCTAssertEqual(engine.bannerCandidate, candidate)
        XCTAssertTrue(engine.ingest(processes: slackInput, atMs: 2600).isEmpty, "Banner must not re-emit while already shown")

        // Input stops -> banner dismisses and debounce resets.
        XCTAssertEqual(engine.ingest(processes: [], atMs: 3000), [.dismissBanner])
        XCTAssertNil(engine.bannerCandidate)
        XCTAssertTrue(engine.ingest(processes: slackInput, atMs: 4000).isEmpty)
        XCTAssertTrue(engine.ingest(processes: slackInput, atMs: 5999).isEmpty)
        XCTAssertEqual(engine.ingest(processes: slackInput, atMs: 6000).count, 1)

        // Recording-active suppresses new banners.
        var busyEngine = MeetingDetectionEngine(debounceMs: 2000, autoStopDelayMs: 15_000)
        XCTAssertTrue(busyEngine.ingest(processes: slackInput, atMs: 0, recordingActive: true).isEmpty)
        XCTAssertTrue(busyEngine.ingest(processes: slackInput, atMs: 2000, recordingActive: true).isEmpty)
        XCTAssertNil(busyEngine.bannerCandidate)

        // Ignored app never triggers.
        var ignoredEngine = MeetingDetectionEngine(debounceMs: 2000, autoStopDelayMs: 15_000)
        XCTAssertTrue(ignoredEngine.ingest(processes: slackInput, ignoredBundleIDs: ["com.tinyspeck.slackmacgap"], atMs: 0).isEmpty)
        XCTAssertTrue(ignoredEngine.ingest(processes: slackInput, ignoredBundleIDs: ["com.tinyspeck.slackmacgap"], atMs: 3000).isEmpty)
        XCTAssertNil(ignoredEngine.bannerCandidate)

        // Instant zero-click auto-start (D-05) + 15 s auto-stop after input released.
        let zoomInput = [AudioProcessSnapshot(pid: 300, audioObjectID: 4, bundleID: "us.zoom.xos", name: "zoom.us", isRunningInput: true)]
        var autoEngine = MeetingDetectionEngine(debounceMs: 2000, autoStopDelayMs: 15_000)
        XCTAssertTrue(autoEngine.ingest(processes: zoomInput, atMs: 0, instantAutoStart: true).isEmpty)
        let autoDecisions = autoEngine.ingest(processes: zoomInput, atMs: 2000, instantAutoStart: true)
        XCTAssertEqual(autoDecisions.count, 1)
        guard case let .autoStart(autoCandidate) = autoDecisions[0] else {
            return XCTFail("Expected autoStart, got \(autoDecisions)")
        }
        XCTAssertEqual(autoCandidate.platform, .zoom)
        XCTAssertNil(autoEngine.bannerCandidate)
        XCTAssertEqual(autoEngine.autoStartedCandidate, autoCandidate)

        // Still in call: no auto-stop.
        XCTAssertTrue(autoEngine.ingest(processes: zoomInput, atMs: 30_000, instantAutoStart: true).isEmpty)
        // Muted, but the call still plays: 15 s. Neither: the call is over after 5 s.
        let zoomOutput = [AudioProcessSnapshot(pid: 300, audioObjectID: 4, bundleID: "us.zoom.xos", name: "zoom.us", isRunningOutput: true)]
        var mutedEngine = autoEngine
        XCTAssertTrue(mutedEngine.ingest(processes: zoomOutput, atMs: 40_000, instantAutoStart: true).isEmpty)
        XCTAssertTrue(mutedEngine.ingest(processes: zoomOutput, atMs: 54_999, instantAutoStart: true).isEmpty)
        XCTAssertEqual(mutedEngine.ingest(processes: zoomOutput, atMs: 55_000, instantAutoStart: true), [.autoStop])
        // Muted for a while, then a moment without sound, as when the headset is switched: the call goes on.
        var switchingEngine = autoEngine
        XCTAssertTrue(switchingEngine.ingest(processes: zoomOutput, atMs: 40_000, instantAutoStart: true).isEmpty)
        XCTAssertTrue(switchingEngine.ingest(processes: [], atMs: 48_000, instantAutoStart: true).isEmpty)
        XCTAssertTrue(switchingEngine.ingest(processes: zoomOutput, atMs: 48_500, instantAutoStart: true).isEmpty)
        // A helper that is only known through its parent still holds the microphone.
        let helper = [AudioProcessSnapshot(pid: 300, audioObjectID: 4, bundleID: "us.zoom.xos", name: "zoom.us"),
                      AudioProcessSnapshot(pid: 301, audioObjectID: 5, bundleID: "", name: "capture", isRunningInput: true, parentPID: 300)]
        var helperEngine = autoEngine
        XCTAssertTrue(helperEngine.ingest(processes: helper, atMs: 40_000, instantAutoStart: true).isEmpty)
        XCTAssertTrue(helperEngine.ingest(processes: helper, atMs: 60_000, instantAutoStart: true).isEmpty)
        XCTAssertTrue(autoEngine.ingest(processes: [], atMs: 40_000, instantAutoStart: true).isEmpty)
        XCTAssertTrue(autoEngine.ingest(processes: [], atMs: 44_999, instantAutoStart: true).isEmpty)
        XCTAssertEqual(autoEngine.ingest(processes: [], atMs: 45_000, instantAutoStart: true), [.autoStop])
        XCTAssertNil(autoEngine.autoStartedCandidate)

        // Manual recording start clears auto-stop tracking permanently.
        var manualEngine = MeetingDetectionEngine(debounceMs: 2000, autoStopDelayMs: 15_000)
        manualEngine.markManualRecordingStarted()
        XCTAssertNil(manualEngine.autoStartedCandidate)
        XCTAssertTrue(manualEngine.ingest(processes: [], atMs: 1000).isEmpty)
    }

    @MainActor
    func testLiveDetectorShowsBannerAfterDebounceAndDismisses() {
        let slackInput = [AudioProcessSnapshot(pid: 301, audioObjectID: 5, bundleID: "com.tinyspeck.slackmacgap.helper", name: "Slack Helper", isRunningInput: true)]
        var currentProcesses: [AudioProcessSnapshot] = slackInput
        let detector = MeetingDetector(database: nil, scanner: { currentProcesses })
        XCTAssertTrue(MeetingDetector.copyNotice(localOnly: true).contains("stay on my Mac"))
        XCTAssertFalse(MeetingDetector.copyNotice(localOnly: false).contains("my Mac"), "A cloud summary leaves this Mac")
        XCTAssertEqual(MeetingDetector.countdownDurationMs, 10_000)

        detector.pollTick(atMs: 0)
        XCTAssertNil(detector.pendingCandidate)
        detector.pollTick(atMs: 1000)
        XCTAssertNil(detector.pendingCandidate)
        detector.pollTick(atMs: 2000)
        XCTAssertEqual(detector.pendingCandidate?.platform, .slackHuddle)
        XCTAssertNil(detector.pendingCandidate?.calendarEventID)
        XCTAssertEqual(detector.countdownRemainingMs, 10_000)

        detector.dismissBanner()
        XCTAssertNil(detector.pendingCandidate)
        XCTAssertEqual(detector.countdownRemainingMs, 0)

        // 10 s countdown banner path: the call ends, then a new call debounces and triggers again.
        currentProcesses = []
        detector.pollTick(atMs: 3000)
        currentProcesses = slackInput
        detector.pollTick(atMs: 10_000)
        detector.pollTick(atMs: 12_000)
        XCTAssertNotNil(detector.pendingCandidate)
        final class CallbackBox: @unchecked Sendable {
            var candidate: MeetingCandidate?
            var autoDetected = false
        }
        let box = CallbackBox()
        detector.onStartRequested = { candidate, autoDetected in
            box.candidate = candidate
            box.autoDetected = autoDetected
        }
        detector.startPendingMeeting()
        XCTAssertEqual(box.candidate?.platform, .slackHuddle)
        XCTAssertTrue(box.autoDetected)
        XCTAssertNil(detector.pendingCandidate)
    }

    @MainActor
    func testPollTickMapsSafariWebKitHelperToSafariMeetURL() {
        let safariProcesses = [
            AudioProcessSnapshot(pid: 700, audioObjectID: 10, bundleID: "com.apple.Safari", name: "Safari", isRunningInput: false, isRunningOutput: true),
            AudioProcessSnapshot(pid: 701, audioObjectID: 11, bundleID: "com.apple.WebKit.WebContent", name: "Web Content", isRunningInput: true)
        ]
        var requestedBrowsers: [(bundleID: String, name: String)] = []
        let detector = MeetingDetector(
            database: nil,
            scanner: { safariProcesses },
            browserTabProvider: { browsers in
                requestedBrowsers = browsers
                return .meetURL(url: "https://meet.google.com/abc-defg-hij", title: "Safari Meet")
            }
        )

        detector.pollTick(atMs: 0)
        XCTAssertEqual(requestedBrowsers.map(\.bundleID), ["com.apple.Safari"])
        XCTAssertEqual(requestedBrowsers.first?.name, "Safari")
        XCTAssertNil(detector.pendingCandidate)

        detector.pollTick(atMs: 2000)
        XCTAssertEqual(detector.pendingCandidate?.platform, .googleMeet)
        XCTAssertEqual(detector.pendingCandidate?.bundleID, "com.apple.Safari")
        XCTAssertEqual(detector.pendingCandidate?.title, "Safari Meet")
        XCTAssertEqual(detector.pendingCandidate?.processIDs, [701])

        // Non-browser WebKit clients without Safari running must not be mapped to Safari.
        let webkitOnly = [
            AudioProcessSnapshot(pid: 800, audioObjectID: 12, bundleID: "com.apple.WebKit.WebContent", name: "Web Content", isRunningInput: true)
        ]
        var nonBrowserQueries = 0
        let nonBrowserDetector = MeetingDetector(
            database: nil,
            scanner: { webkitOnly },
            browserTabProvider: { _ in
                nonBrowserQueries += 1
                return .meetURL(url: "https://meet.google.com/false-positive", title: "False positive")
            }
        )
        nonBrowserDetector.pollTick(atMs: 0)
        nonBrowserDetector.pollTick(atMs: 2000)
        XCTAssertEqual(nonBrowserQueries, 0)
        XCTAssertNil(nonBrowserDetector.pendingCandidate)
    }

    // MARK: - One offer per call

    private static let chromeOnMic = AudioProcessSnapshot(pid: 400, audioObjectID: 6, bundleID: "com.google.Chrome", name: "Google Chrome", isRunningInput: true)
    private static let safariOnMic = AudioProcessSnapshot(pid: 500, audioObjectID: 8, bundleID: "com.apple.Safari", name: "Safari", isRunningInput: true)
    private static let zoomOnMic = AudioProcessSnapshot(pid: 300, audioObjectID: 4, bundleID: "us.zoom.xos", name: "zoom.us", isRunningInput: true)
    private static let slackOnMic = AudioProcessSnapshot(pid: 301, audioObjectID: 5, bundleID: "com.tinyspeck.slackmacgap", name: "Slack", isRunningInput: true)
    private static let meetTab = BrowserTabCheckResult.meetURL(url: "https://meet.google.com/abc-defg-hij", title: "Weekly sync")
    private static let otherTab = BrowserTabCheckResult.nonMeeting(url: "https://example.com", title: nil)

    func testAnotherTabDuringACallDoesNotBringTheBannerBack() {
        let chrome = [Self.chromeOnMic]
        var engine = MeetingDetectionEngine()
        _ = engine.ingest(processes: chrome, browserTab: Self.meetTab, atMs: 0)
        XCTAssertEqual(engine.ingest(processes: chrome, browserTab: Self.meetTab, atMs: 2000).count, 1)
        XCTAssertTrue(engine.ingest(processes: chrome, browserTab: Self.otherTab, atMs: 2500).isEmpty, "The banner stays up")
        engine.clearBanner() // The user closes it.
        _ = engine.ingest(processes: chrome, browserTab: Self.otherTab, atMs: 3000)
        XCTAssertTrue(engine.ingest(processes: chrome, browserTab: Self.meetTab, atMs: 3500).isEmpty)
        XCTAssertTrue(engine.ingest(processes: chrome, browserTab: Self.meetTab, atMs: 6000).isEmpty, "It is still the same call")
        // A second without the microphone: the next call is offered again.
        _ = engine.ingest(processes: [], atMs: 6500)
        _ = engine.ingest(processes: chrome, browserTab: Self.meetTab, atMs: 7500)
        XCTAssertEqual(engine.ingest(processes: chrome, browserTab: Self.meetTab, atMs: 9500).count, 1)
    }

    func testAStoppedRecordingDoesNotStartAgainInTheSameCall() {
        let zoom = [Self.zoomOnMic]
        let quiet = [AudioProcessSnapshot(pid: 300, audioObjectID: 4, bundleID: "us.zoom.xos", name: "zoom.us")]
        var engine = MeetingDetectionEngine()
        _ = engine.ingest(processes: zoom, atMs: 0, instantAutoStart: true)
        XCTAssertEqual(engine.ingest(processes: zoom, atMs: 2000, instantAutoStart: true).count, 1)
        engine.markRecordingStopped()
        _ = engine.ingest(processes: quiet, atMs: 2500, instantAutoStart: true)
        _ = engine.ingest(processes: zoom, atMs: 3000, instantAutoStart: true)
        XCTAssertTrue(engine.ingest(processes: zoom, atMs: 5000, instantAutoStart: true).isEmpty)
        _ = engine.ingest(processes: quiet, atMs: 5500, instantAutoStart: true)
        _ = engine.ingest(processes: zoom, atMs: 6500, instantAutoStart: true)
        XCTAssertEqual(engine.ingest(processes: zoom, atMs: 8500, instantAutoStart: true).count, 1, "A new call")
        // Muted: Zoom gives up the microphone but still plays the call.
        engine.markRecordingStopped()
        let muted = [AudioProcessSnapshot(pid: 300, audioObjectID: 4, bundleID: "us.zoom.xos", name: "zoom.us", isRunningOutput: true)]
        _ = engine.ingest(processes: muted, atMs: 9000, instantAutoStart: true)
        _ = engine.ingest(processes: muted, atMs: 12_000, instantAutoStart: true)
        _ = engine.ingest(processes: zoom, atMs: 12_500, instantAutoStart: true)
        XCTAssertTrue(engine.ingest(processes: zoom, atMs: 15_000, instantAutoStart: true).isEmpty)
    }

    func testACallThatGoesOnAfterAnAutomaticStopIsOfferedAgain() {
        var engine = MeetingDetectionEngine()
        _ = engine.ingest(processes: [Self.zoomOnMic], atMs: 0, instantAutoStart: true)
        XCTAssertEqual(engine.ingest(processes: [Self.zoomOnMic], atMs: 2000, instantAutoStart: true).count, 1)
        let muted = [AudioProcessSnapshot(pid: 300, audioObjectID: 4, bundleID: "us.zoom.xos", name: "zoom.us", isRunningOutput: true)]
        _ = engine.ingest(processes: muted, atMs: 3000, instantAutoStart: true)
        XCTAssertEqual(engine.ingest(processes: muted, atMs: 18_000, instantAutoStart: true), [.autoStop])
        _ = engine.ingest(processes: [Self.zoomOnMic], atMs: 20_000, instantAutoStart: true)
        XCTAssertEqual(engine.ingest(processes: [Self.zoomOnMic], atMs: 22_000, instantAutoStart: true).count, 1)
    }

    func testACallThatBeginsBeforeTheLastRecordingEndsIsOffered() {
        var engine = MeetingDetectionEngine()
        _ = engine.ingest(processes: [Self.zoomOnMic], atMs: 0, instantAutoStart: true)
        XCTAssertEqual(engine.ingest(processes: [Self.zoomOnMic], atMs: 2000, instantAutoStart: true).count, 1)
        let next = [AudioProcessSnapshot(pid: 300, audioObjectID: 4, bundleID: "us.zoom.xos", name: "zoom.us", isRunningOutput: true), Self.chromeOnMic]
        var decisions: [MeetingDetectionDecision] = []
        for atMs in stride(from: Int64(2500), through: 22_500, by: 500) {
            let isRecording = !decisions.contains(.autoStop)
            decisions += engine.ingest(processes: next, browserTab: Self.meetTab, atMs: atMs, instantAutoStart: true, recordingActive: isRecording)
        }
        XCTAssertEqual(decisions.first, .autoStop)
        guard decisions.count == 2, case let .autoStart(candidate) = decisions[1] else { return XCTFail("\(decisions)") }
        XCTAssertEqual(candidate.bundleID, "com.google.Chrome")
    }

    func testAppsWhoseNamesOnlyContainACallAppAreNotCalls() {
        let dialpad = [AudioProcessSnapshot(pid: 700, audioObjectID: 1, bundleID: "com.electron.dialpad", name: "Dialpad", isRunningInput: true)]
        XCTAssertNil(MeetingCandidateResolver.resolve(processes: dialpad))
        let zoomIt = [AudioProcessSnapshot(pid: 302, audioObjectID: 2, bundleID: "com.example.zoomit", name: "ZoomIt", isRunningInput: true)]
        var engine = MeetingDetectionEngine()
        _ = engine.ingest(processes: [Self.zoomOnMic], atMs: 0, instantAutoStart: true)
        XCTAssertEqual(engine.ingest(processes: [Self.zoomOnMic], atMs: 2000, instantAutoStart: true).count, 1)
        _ = engine.ingest(processes: zoomIt, atMs: 2500, instantAutoStart: true)
        XCTAssertEqual(engine.ingest(processes: zoomIt, atMs: 17_500, instantAutoStart: true), [.autoStop])
    }

    private static func app(_ bundleID: String, mic: Bool = false, sound: Bool = false) -> AudioProcessSnapshot {
        AudioProcessSnapshot(pid: 900, audioObjectID: 90, bundleID: bundleID, isRunningInput: mic, isRunningOutput: sound)
    }

    func testPersonalCallsAreFoundButVoiceMessagesAreNot() throws {
        for (bundleID, platform) in [
            ("com.apple.avconferenced", MeetingPlatform.faceTime), ("net.whatsapp.WhatsApp", .whatsApp),
            ("ru.keepcoder.Telegram", .telegram), ("org.telegram.desktop", .telegram)
        ] {
            XCTAssertNil(MeetingCandidateResolver.resolve(processes: [Self.app(bundleID, mic: true)]), "\(bundleID): a voice message")
            XCTAssertNil(MeetingCandidateResolver.resolve(processes: [Self.app(bundleID, sound: true)]), "\(bundleID): a video")
            let call = try XCTUnwrap(MeetingCandidateResolver.resolve(
                processes: [Self.app(bundleID, mic: true, sound: true)], calendarTitle: "Board meeting", calendarEventID: "e", attendees: ["Ana"]
            ))
            XCTAssertEqual(call.platform, platform)
            XCTAssertEqual(call.title, "\(platform.rawValue) Call", "Not the meeting in the calendar")
            XCTAssertEqual(call.attendees, [])
            XCTAssertNil(call.calendarEventID)
        }
        XCTAssertNil(MeetingCandidateResolver.resolve(
            processes: [Self.app("com.apple.avconferenced", mic: true, sound: true)], ignoredBundleIDs: ["com.apple.FaceTime"]
        ))
    }

    func testAMutedPersonalCallIsRecordedUntilItEnds() {
        var engine = MeetingDetectionEngine()
        let call = [Self.app("com.apple.avconferenced", mic: true, sound: true)]
        _ = engine.ingest(processes: call, atMs: 0, instantAutoStart: true)
        XCTAssertEqual(engine.ingest(processes: call, atMs: 2000, instantAutoStart: true).count, 1)
        let muted = [Self.app("com.apple.avconferenced", sound: true)]
        for atMs in stride(from: Int64(2500), through: 60_000, by: 500) {
            XCTAssertEqual(engine.ingest(processes: muted, atMs: atMs, instantAutoStart: true, recordingActive: true), [])
        }
        let over = [Self.app("com.apple.avconferenced")]
        XCTAssertEqual(engine.ingest(processes: over, atMs: 60_500, instantAutoStart: true, recordingActive: true), [])
        XCTAssertEqual(engine.ingest(processes: over, atMs: 65_500, instantAutoStart: true, recordingActive: true), [.autoStop])
    }

    @MainActor
    func testCallsInWhatsAppAndTelegramInTheBrowserAreFound() {
        XCTAssertEqual(BrowserTabChecker.messenger("https://web.whatsapp.com/"), .whatsApp)
        XCTAssertEqual(BrowserTabChecker.messenger("https://web.telegram.org/k/#@someone"), .telegram)
        XCTAssertNil(BrowserTabChecker.messenger("https://example.com/web.whatsapp.com"))
        let recording = Self.app("com.google.Chrome.helper", mic: true), calling = Self.app("com.google.Chrome.helper", mic: true, sound: true)
        XCTAssertNil(MeetingCandidateResolver.resolve(processes: [recording], browserTab: .messenger(.whatsApp)))
        let call = MeetingCandidateResolver.resolve(processes: [calling], browserTab: .messenger(.whatsApp))
        XCTAssertEqual(call?.platform, .whatsApp)
        XCTAssertEqual(call?.bundleID, "com.google.Chrome")
        let meetAndTelegram = [Self.chromeOnMic, Self.app("ru.keepcoder.Telegram", mic: true, sound: true)]
        XCTAssertEqual(MeetingCandidateResolver.resolve(processes: meetAndTelegram, browserTab: Self.meetTab)?.platform, .googleMeet)
    }

    @MainActor
    func testIgnoringWhatsAppInTheBrowserKeepsMeet() {
        var tab = BrowserTabCheckResult.messenger(.whatsApp)
        let detector = MeetingDetector(database: nil, scanner: { [Self.app("com.google.Chrome", mic: true, sound: true)] }, browserTabProvider: { _ in tab })
        detector.pollTick(atMs: 0)
        detector.pollTick(atMs: 2000)
        XCTAssertEqual(detector.pendingCandidate?.platform, .whatsApp)
        detector.ignorePendingApp()
        XCTAssertNil(MeetingCandidateResolver.resolve(
            processes: [Self.app("com.google.Chrome", mic: true, sound: true)], ignoredBundleIDs: ["net.whatsapp.WhatsApp"], browserTab: tab
        ))
        tab = Self.meetTab
        XCTAssertEqual(MeetingCandidateResolver.resolve(
            processes: [Self.app("com.google.Chrome", mic: true, sound: true)], ignoredBundleIDs: ["net.whatsapp.WhatsApp"], browserTab: tab
        )?.platform, .googleMeet)
    }

    func testAVideoAfterATelegramCallDoesNotRecordForever() {
        var engine = MeetingDetectionEngine()
        let call = [Self.app("ru.keepcoder.Telegram", mic: true, sound: true)], video = [Self.app("ru.keepcoder.Telegram", sound: true)]
        _ = engine.ingest(processes: call, atMs: 0, instantAutoStart: true)
        XCTAssertEqual(engine.ingest(processes: call, atMs: 2000, instantAutoStart: true).count, 1)
        XCTAssertEqual(engine.ingest(processes: video, atMs: 3000, instantAutoStart: true, recordingActive: true), [])
        XCTAssertEqual(engine.ingest(processes: video, atMs: 100_000, instantAutoStart: true, recordingActive: true), [], "Only muted")
        XCTAssertEqual(engine.ingest(processes: video, atMs: 123_000, instantAutoStart: true, recordingActive: true), [.autoStop])
    }

    @MainActor
    func testTheMeetTabIsCreditedToItsOwnBrowser() {
        let both = [Self.chromeOnMic, Self.safariOnMic]
        let detector = MeetingDetector(database: nil, scanner: { both }, browserTabProvider: { browsers in
            browsers.contains { $0.bundleID == "com.apple.Safari" } ? Self.meetTab : Self.otherTab
        })
        detector.instantAutoStart = false
        detector.pollTick(atMs: 0)
        detector.pollTick(atMs: 2000)
        XCTAssertEqual(detector.pendingCandidate?.bundleID, "com.apple.Safari")
        XCTAssertEqual(detector.pendingCandidate?.processIDs, [500])
    }

    func testAnotherBrowserDoesNotKeepAMeetRecordingGoing() {
        var engine = MeetingDetectionEngine()
        _ = engine.ingest(processes: [Self.chromeOnMic], browserTab: Self.meetTab, atMs: 0, instantAutoStart: true)
        XCTAssertEqual(engine.ingest(processes: [Self.chromeOnMic], browserTab: Self.meetTab, atMs: 2000, instantAutoStart: true).count, 1)
        let after = [AudioProcessSnapshot(pid: 400, audioObjectID: 6, bundleID: "com.google.Chrome", name: "Google Chrome", isRunningOutput: true), Self.safariOnMic]
        _ = engine.ingest(processes: after, browserTab: Self.otherTab, atMs: 20_000, instantAutoStart: true)
        XCTAssertEqual(engine.ingest(processes: after, browserTab: Self.otherTab, atMs: 35_000, instantAutoStart: true), [.autoStop])
    }

    @MainActor
    func testOnlyMeetsOwnAddressIsAMeetCall() {
        XCTAssertTrue(BrowserTabChecker.isMeet("https://meet.google.com/abc-defg-hij"))
        XCTAssertTrue(BrowserTabChecker.isMeet("https://MEET.google.com/abc-defg-hij?authuser=1"))
        for url in ["https://meet.google.com.evil.com/x", "https://notmeet.google.com/", "https://evil.com/?q=meet.google.com", ""] {
            XCTAssertFalse(BrowserTabChecker.isMeet(url), url)
        }
    }

    @MainActor
    func testABannerGivesWayToTheNextCallApp() {
        var current = [Self.slackOnMic]
        let detector = MeetingDetector(database: nil, scanner: { current })
        detector.instantAutoStart = false
        detector.pollTick(atMs: 0)
        detector.pollTick(atMs: 2000)
        XCTAssertEqual(detector.pendingCandidate?.platform, .slackHuddle)
        // Zoom joins while Slack still holds the microphone.
        current = [Self.slackOnMic, Self.zoomOnMic]
        detector.pollTick(atMs: 2500)
        detector.pollTick(atMs: 4500)
        XCTAssertEqual(detector.pendingCandidate?.platform, .zoom)
        // And the new banner still goes when its own call ends.
        current = []
        detector.pollTick(atMs: 5000)
        XCTAssertNil(detector.pendingCandidate)
    }

    func testMeetingDetectionDoesNotUseTheWallClock() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let detector = try String(contentsOf: root.appendingPathComponent("Sources/OpenWisprCore/Audio/MeetingDetector.swift"), encoding: .utf8)
        XCTAssertFalse(detector.contains("EpochClock.nowMs()"), "A clock that is set back must not delay the end of a recording")
        XCTAssertTrue(detector.contains("systemUptime"))
    }

    func testTwoAudioObjectsOfOneProcessDoNotCrash() {
        let twice = [
            AudioProcessSnapshot(pid: 42, audioObjectID: 1, bundleID: "us.zoom.xos", name: "zoom.us"),
            AudioProcessSnapshot(pid: 42, audioObjectID: 2, bundleID: "us.zoom.xos", name: "zoom.us", isRunningInput: true)
        ]
        XCTAssertEqual(MeetingCandidateResolver.resolve(processes: twice)?.platform, .zoom)
    }

    // MARK: - Process tap stereo downmix & route-change loop guard (Opus 5.6 review)

    func testProcessTapReadsInterleavedStereoAtCorrectFrameRate() {
        // Interleaved stereo at 16 kHz: frames [L,R] = [1,0], [0,0], [1,0], [0,0]
        let interleaved: [Float] = [1, 0, 0, 0, 1, 0, 0, 0]
        let bufferList = AudioBufferList.allocate(maximumBuffers: 1)
        defer { free(bufferList.unsafeMutablePointer) }
        interleaved.withUnsafeBufferPointer { source in
            bufferList[0] = AudioBuffer(
                mNumberChannels: 2,
                mDataByteSize: UInt32(source.count * MemoryLayout<Float>.size),
                mData: UnsafeMutableRawPointer(mutating: source.baseAddress)
            )
            let samples = ProcessTapCapture.readMonoSamples(from: UnsafePointer(bufferList.unsafeMutablePointer), inputSampleRate: 16_000)
            XCTAssertEqual(samples.count, 4, "4 stereo frames must produce 4 mono frames, not 8")
            XCTAssertEqual(samples[0], 0.5, accuracy: 0.001)
            XCTAssertEqual(samples[1], 0, accuracy: 0.001)
            XCTAssertEqual(samples[2], 0.5, accuracy: 0.001)
            XCTAssertEqual(samples[3], 0, accuracy: 0.001)
        }

        // Non-interleaved stereo: two buffers of one channel each.
        let left: [Float] = [1, 0]
        let right: [Float] = [0, 0]
        let planar = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(planar.unsafeMutablePointer) }
        left.withUnsafeBufferPointer { l in
            right.withUnsafeBufferPointer { r in
                planar[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(l.count * 4), mData: UnsafeMutableRawPointer(mutating: l.baseAddress))
                planar[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(r.count * 4), mData: UnsafeMutableRawPointer(mutating: r.baseAddress))
                let samples = ProcessTapCapture.readMonoSamples(from: UnsafePointer(planar.unsafeMutablePointer), inputSampleRate: 16_000)
                XCTAssertEqual(samples.count, 2)
                XCTAssertEqual(samples[0], 0.5, accuracy: 0.001)
                XCTAssertEqual(samples[1], 0, accuracy: 0.001)
            }
        }
    }

    func testRouteChangeCoalescerPreventsRebuildLoops() {
        var coalescer = RouteChangeCoalescer(minimumIntervalMs: 750)
        XCTAssertTrue(coalescer.shouldHandle(atMs: 1000))
        XCTAssertFalse(coalescer.shouldHandle(atMs: 1100), "Rapid configuration notifications during rebuild are ignored")
        XCTAssertFalse(coalescer.shouldHandle(atMs: 1749))
        XCTAssertTrue(coalescer.shouldHandle(atMs: 1750))
        XCTAssertFalse(coalescer.shouldHandle(atMs: 2000))
        XCTAssertTrue(coalescer.shouldHandle(atMs: 2500))
    }

    // MARK: - Live draft transcription

    private struct LiveDraftTranscriber: DictationTranscribing {
        func transcribe(samples: [Float]) async throws -> String {
            "live \(samples.count)"
        }
    }

    func testLiveDraftTurnsAreTranscribedEveryFiveSeconds() async throws {
        let root = try makeTempDirectory()
        let db = try makeDatabase(in: root)
        let controller = makeController(database: db, root: root, clock: ClockBox(now: 0), disk: MutableDiskSpace(bytes: 20_000_000_000))
        let recorder = EventRecorder()
        controller.setEventHandler(recorder.handler)
        controller.setDraftTranscriber(LiveDraftTranscriber())
        let meeting = try controller.startMeeting(platform: .zoom, title: "Live call", atMs: 0)

        controller.appendYou([0.5, 0.4], atMs: 1000)
        controller.appendRemote([0.2, 0.2], atMs: 1000)
        // 6.5 s: flushes the first 5 s window and schedules live transcription.
        controller.appendRemote([0.1], atMs: 6500)

        // Poll for the async draft transcription to update the draft turns.
        var turns: [Turn] = []
        for _ in 0..<200 {
            turns = try db.turns(meetingID: meeting.id)
            if turns.count == 2, turns.allSatisfy({ !$0.text.isEmpty }) { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(turns.count, 2)
        let youTurn = try XCTUnwrap(turns.first { $0.channelValue == .you })
        let remoteTurn = try XCTUnwrap(turns.first { $0.channelValue == .remote })
        XCTAssertEqual(youTurn.text, "live 2", "You draft turn is transcribed from its 5 s audio window")
        XCTAssertEqual(remoteTurn.text, "live 3", "Remote draft turn is transcribed from its 5 s audio window")

        // Transcript text is immediately searchable while the meeting is still recording.
        XCTAssertEqual(try db.searchMeetings(query: "live").map(\.meeting.id), [meeting.id])

        // The transcription event was published so the UI can refresh live.
        var sawEvent = false
        for _ in 0..<50 {
            if recorder.events.contains(where: { if case .draftTurnsTranscribed(meeting.id, 2) = $0 { return true }; return false }) {
                sawEvent = true
                break
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(sawEvent)
    }

    // MARK: - Resampling helper

    func testProcessTapResamplesTo16kHz() {
        let input = tone(4800, amplitude: 0.3) // 100 ms at 48 kHz
        let resampled = ProcessTapCapture.resampleTo16k(input, inputRate: 48_000)
        XCTAssertEqual(resampled.count, 1600, "48 kHz → 16 kHz must produce 1/3 the frames")
        XCTAssertGreaterThan(resampled.map { abs($0) }.max() ?? 0, 0.05)
        XCTAssertEqual(ProcessTapCapture.resampleTo16k([0.1, 0.2], inputRate: 16_000), [0.1, 0.2])
        XCTAssertTrue(ProcessTapCapture.resampleTo16k([], inputRate: 48_000).isEmpty)
    }

    func testAChunkSizeBeyondTheFileDoesNotCrash() throws {
        let size: [UInt8] = [0x7f] + [UInt8](repeating: 0xff, count: 7)
        let data = Data(Array("caff".utf8) + [0, 1, 0, 0] + Array("desc".utf8) + size)
        XCTAssertEqual(try CAFWriter.parseSamples(from: data), [])
    }

    func testWordsAfterAPrivateDictationAndASleepKeepTheirTime() async throws {
        struct Names: DictationTranscribing {
            func transcribe(samples: [Float]) async throws -> String {
                Set(samples.map { Int(($0 * 10).rounded()) }).subtracting([0]).sorted().map(String.init).joined(separator: " ")
            }
        }
        func said(_ word: Int) -> [Float] { [Float](repeating: Float(word) / 10, count: 80_000) }
        let root = try makeTempDirectory()
        let db = try makeDatabase(in: root)
        let controller = makeController(database: db, root: root, clock: ClockBox(now: 0), disk: MutableDiskSpace(bytes: 20_000_000_000))
        func youTexts(_ id: String) async throws -> [String] {
            _ = await PostMeetingDiarizer(database: db, diarizer: nil, transcriber: Names()).processMeeting(
                meetingID: id, remoteSamples: [], youSamples: try controller.readAudio(meetingID: id, channel: .you)
            )
            return try db.turns(meetingID: id).filter { $0.channelValue == .you }.map(\.text)
        }

        // The microphone is off during the dictation, so nothing arrives.
        let dictated = try controller.startMeeting(platform: .zoom, title: "Dictation", atMs: 0)
        controller.appendYou(said(1), atMs: 5_000)
        controller.beginPrivateDictation(atMs: 5_000)
        controller.endPrivateDictation(atMs: 10_000)
        controller.appendYou(said(2), atMs: 15_000)
        controller.appendYou(said(3), atMs: 20_000)
        controller.stopMeeting(atMs: 20_000)
        let afterDictation = try await youTexts(dictated.id)
        XCTAssertEqual(afterDictation, ["1", "2", "3"])

        let slept = try controller.startMeeting(platform: .zoom, title: "Sleep", atMs: 0)
        controller.appendYou(said(1), atMs: 5_000)
        controller.handleWillSleep(atMs: 5_000)
        _ = try controller.resumeInterruptedMeeting(meetingID: slept.id, atMs: 3_600_000)
        controller.appendYou(said(2), atMs: 3_605_000)
        controller.stopMeeting(atMs: 3_605_000)
        let afterSleep = try await youTexts(slept.id)
        XCTAssertEqual(afterSleep, ["1", "2"])
    }

    func testRecoveryCoversTheAudioAfterTheLastDraft() async throws {
        struct Names: DictationTranscribing {
            func transcribe(samples: [Float]) async throws -> String {
                Set(samples.map { Int(($0 * 10).rounded()) }).sorted().map(String.init).joined(separator: " ")
            }
        }
        let root = try makeTempDirectory()
        let db = try makeDatabase(in: root)
        let disk = MutableDiskSpace(bytes: 20_000_000_000)
        let crashed = makeController(database: db, root: root, clock: ClockBox(now: 0), disk: disk)
        let id = try crashed.startMeeting(platform: .zoom, title: "Crash", atMs: 0).id
        for second in 1...9 {
            crashed.appendYou([Float](repeating: Float(second) / 10, count: 16_000), atMs: Int64(second) * 1000)
        }
        let relaunched = makeController(database: db, root: root, clock: ClockBox(now: 60_000), disk: disk)
        _ = try relaunched.recoverOrphanedMeeting(meetingID: id)
        _ = await PostMeetingDiarizer(database: db, diarizer: nil, transcriber: Names()).processMeeting(
            meetingID: id, remoteSamples: [], youSamples: try relaunched.readAudio(meetingID: id, channel: .you)
        )
        XCTAssertEqual(try db.turns(meetingID: id).map(\.text).joined(separator: " "), "1 2 3 4 5 6 7 8 9")
    }

    func testOthersAreKeptUntilTheEndOfAPrivateDictation() throws {
        let root = try makeTempDirectory()
        let db = try makeDatabase(in: root)
        let controller = makeController(database: db, root: root, clock: ClockBox(now: 0), disk: MutableDiskSpace(bytes: 20_000_000_000))
        let id = try controller.startMeeting(platform: .zoom, title: "Call", atMs: 0).id
        controller.appendRemote(tone(16_000), atMs: 2_000)
        controller.beginPrivateDictation(atMs: 2_500)
        controller.appendRemote(tone(16_000), atMs: 4_000)
        controller.endPrivateDictation(atMs: 4_000)
        controller.appendRemote(tone(16_000), atMs: 5_000)
        controller.stopMeeting(atMs: 5_000)
        let remote = try db.turns(meetingID: id).filter { $0.channelValue == .remote }
        XCTAssertEqual(remote.map { [$0.startMs, $0.endMs] }, [[0, 2_500], [2_500, 4_000], [4_000, 5_000]])
    }

    func testAMeetingStoppedByAFullDiskIsStillFinished() throws {
        let root = try makeTempDirectory()
        let db = try makeDatabase(in: root)
        let disk = MutableDiskSpace(bytes: 500_000_000)
        let controller = makeController(database: db, root: root, clock: ClockBox(now: 0), disk: disk)
        controller.setPostMeetingFinalizationRequired(true)
        let id = try controller.startMeeting(platform: .zoom, title: "Full disk", atMs: 0).id
        disk.bytes = 50_000_000
        controller.appendYou([0.5], atMs: 31_000)
        XCTAssertFalse(controller.isRecording)
        XCTAssertEqual(try controller.pendingFinalizationMeetingIDs(), [id])
    }

    func testOneBadChunkDoesNotCostTheOthers() throws {
        let root = try makeTempDirectory()
        let db = try makeDatabase(in: root)
        let controller = makeController(database: db, root: root, clock: ClockBox(now: 0), disk: MutableDiskSpace(bytes: 20_000_000_000))
        let id = try controller.startMeeting(platform: .zoom, title: "Damaged", atMs: 0).id
        controller.appendYou([Float](repeating: 0.5, count: 1600), atMs: 1_000)
        controller.stopMeeting(atMs: 2_000)
        // A chunk of 100 samples that was left empty by a power loss.
        try Data(count: 268).write(to: root.appendingPathComponent("audio/\(id)/you-00000.caf"))
        let samples = try controller.readAudio(meetingID: id, channel: .you)
        XCTAssertEqual(samples.count, 1700)
        XCTAssertTrue(samples.prefix(100).allSatisfy { $0 == 0 })
        XCTAssertEqual(samples[100], 0.5, accuracy: 0.001)
    }

    func testOthersWhoAreFirstHeardAfterASleepKeepTheirTime() throws {
        let root = try makeTempDirectory()
        let db = try makeDatabase(in: root)
        let controller = makeController(database: db, root: root, clock: ClockBox(now: 0), disk: MutableDiskSpace(bytes: 20_000_000_000))
        let id = try controller.startMeeting(platform: .zoom, title: "Late", atMs: 0).id
        controller.appendYou(tone(160_000), atMs: 10_000)
        controller.handleWillSleep(atMs: 10_000)
        _ = try controller.resumeInterruptedMeeting(meetingID: id, atMs: 900_000)
        controller.appendRemote([Float](repeating: 0.5, count: 16_000), atMs: 901_000)
        controller.stopMeeting(atMs: 901_000)
        let remote = try controller.readAudio(meetingID: id, channel: .remote)
        XCTAssertEqual(remote.firstIndex { $0 != 0 }, 160_000)
        XCTAssertEqual(remote.count, 176_000)
    }

    func testAShortWordBeforeACrashIsCovered() throws {
        let root = try makeTempDirectory()
        let db = try makeDatabase(in: root)
        let disk = MutableDiskSpace(bytes: 20_000_000_000)
        let crashed = makeController(database: db, root: root, clock: ClockBox(now: 0), disk: disk)
        let id = try crashed.startMeeting(platform: .zoom, title: "Yes", atMs: 0).id
        crashed.appendYou(tone(80_000), atMs: 5_000)
        crashed.appendYou(tone(7_200), atMs: 5_450)
        let relaunched = makeController(database: db, root: root, clock: ClockBox(now: 60_000), disk: disk)
        _ = try relaunched.recoverOrphanedMeeting(meetingID: id)
        XCTAssertEqual(try db.turns(meetingID: id).map(\.endMs).max(), 5_450)
    }

    func testAudioThatTheHeaderDoesNotCountYetIsRead() throws {
        let url = try makeTempDirectory().appendingPathComponent("you-00001.caf")
        let writer = try CAFWriter(url: url)
        try writer.append([0.5, 0.5])
        try writer.close()
        let file = try FileHandle(forWritingTo: url)
        try file.seekToEnd()
        try file.write(contentsOf: Data([0, 64, 0, 64]))
        try file.close()
        XCTAssertEqual(try CAFWriter.readSamples(from: url).count, 4)
    }
}
