import XCTest
@testable import OpenWisprCore
@testable import OpenWisprKit

final class MeetSpeakerNamesTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("meet-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func voice(_ cluster: String, _ start: Int64, _ end: Int64) -> DiarizedSegment {
        DiarizedSegment(clusterID: cluster, startMs: start, endMs: end)
    }

    private func said(_ id: String, _ name: String, _ start: Int64, _ end: Int64, call: String = "aaa") -> MeetSpeech {
        MeetSpeech(call: call, id: id, name: name, start: start, end: end)
    }

    private func names(_ segments: [DiarizedSegment], _ speech: [MeetSpeech]) -> [String: String] {
        // Unless a test says what was watched, the page was watched all the time.
        let watched = speech.contains { $0.id.isEmpty } ? [] : [said("", "", 0, 60_000)]
        return MeetSpeakerNames.names(for: segments, speech: speech + watched)
    }

    // MARK: Naming

    func testNamesVoicesWithClearEvidence() {
        let segments = [voice("A", 0, 10_000), voice("B", 10_000, 20_000), voice("A", 20_000, 60_000)]
        // The tab was hidden after 20 s. Voice A keeps the name it got before that.
        let speech = [said("1", "Ana", 100, 9_800), said("2", "Ben", 10_200, 19_900), said("", "", 0, 20_000)]
        XCTAssertEqual(names(segments, speech), ["A": "Ana", "B": "Ben"])
    }

    func testStaysSilentWhenUnsure() {
        let long = [voice("A", 0, 20_000)]
        XCTAssertEqual(names(long, [said("1", "Ana", 0, 2_000)]), [:], "too short")
        XCTAssertEqual(names(long, [said("1", "Ana", 0, 9_000), said("2", "Ben", 9_000, 18_000)]), [:], "evenly split")
        XCTAssertEqual(names(long, [said("1", "Ana", 0, 20_000), said("2", "Ben", 0, 20_000)]), [:], "always together")
        XCTAssertEqual(
            names(long, [said("1", "Ana", 0, 4_000), said("", "", 0, 20_000)]), [:],
            "someone Meet does not show was talking"
        )
        XCTAssertEqual(
            names(long, [said("1", "Ana", 0, 10_000), said("2", "Zoe", 0, 100, call: "bbb")]), [:],
            "two calls at once"
        )
        XCTAssertEqual(
            names(long, [said("1", "Ana", 5_000, 15_000), said("", "", 0, 4_000)]), [:],
            "shown while the page was hidden"
        )
        // Meet shows only Ana, but two voices are heard together for most of that time.
        XCTAssertEqual(
            names([voice("A", 0, 5_000), voice("B", 1_000, 6_000)], [said("1", "Ana", 0, 5_000)]), [:],
            "two voices at once"
        )
    }

    func testTwoParticipantsWithOneNameStayApart() {
        let segments = [voice("A", 0, 5_000), voice("B", 5_000, 10_000), voice("C", 10_000, 15_000)]
        let speech = [said("1", "Alex", 0, 5_000), said("2", "Alex", 5_000, 10_000), said("1", "Alex", 10_000, 15_000)]
        XCTAssertEqual(names(segments, speech), ["A": "Alex", "B": "Alex 2", "C": "Alex"])
    }

    func testMeetNamesCannotPoseAsOwnLabels() {
        XCTAssertEqual(MeetSpeakerNames.cleaned("  Ana\n\u{7} Diaz "), "Ana Diaz")
        for name in ["", " \n", "You", "speaker 2", "Room Speaker 3", "Remote"] {
            XCTAssertNil(MeetSpeakerNames.cleaned(name), name)
        }
    }

    func testAShortenedNameHasNoSpaceAtItsEnd() {
        let start = String(repeating: "a", count: 79)
        XCTAssertEqual(MeetSpeakerNames.cleaned(start + " Diaz"), start)
    }

    func testClockTimesArePlacedOnAudioWithAGap() {
        // The second chunk starts 60 s after the first, but follows it directly in the audio.
        let chunks = [
            MeetSpeakerNames.Chunk(startedAt: 1_000_000, durationMs: 5_000),
            MeetSpeakerNames.Chunk(startedAt: 1_060_000, durationMs: 5_000)
        ]
        let placed = MeetSpeakerNames.place([said("1", "Ana", 1_004_000, 1_062_000)], on: chunks)
        XCTAssertEqual(placed.map { [$0.start, $0.end] }, [[4_000, 5_000], [5_000, 7_000]])
    }

    func testSavedVoiceWinsOverMeetName() {
        let segments = [DiarizedSegment(clusterID: "A", startMs: 0, endMs: 9_000, embedding: [1, 0])]
        let turn = Turn(id: "t", meetingID: "m", channel: .remote, speakerName: "Remote", startMs: 0, endMs: 9_000, text: "Hi")
        let speech = [said("1", "Ana Diaz", 0, 9_000), said("", "", 0, 60_000)]
        func label(_ voiceprints: [Voiceprint]) -> String? {
            SpeakerIdentificationService.assignRemoteTurns(
                meetingID: "m", turns: [turn], diarizedSegments: segments, voiceprints: voiceprints, meetSpeech: speech
            ).first?.speakerName
        }
        XCTAssertEqual(label([]), "Ana Diaz")
        let saved = Voiceprint(displayName: "Ana", embedding: Voiceprint.encode(vector: [1, 0]), sampleCount: 1, createdAt: 0, updatedAt: 0)
        XCTAssertEqual(label([saved]), "Ana")
    }

    func testMeetNameKeepsClearOfASavedName() {
        let segments = [voice("A", 0, 5_000), voice("B", 5_000, 10_000), voice("C", 10_000, 15_000)]
        let speech = [
            said("1", "Alex", 0, 5_000), said("2", "Alex Smith", 5_000, 10_000), said("2", "Alex Smith", 10_000, 15_000),
            said("", "", 0, 15_000)
        ]
        // B is a saved voice named "Alex". A is someone else. C is the same participant as B.
        let result = MeetSpeakerNames.names(for: segments, speech: speech, savedNames: ["B": "Alex"])
        XCTAssertEqual(result, ["A": "Alex 2", "C": "Alex"])
    }

    // MARK: Chrome connection

    private func exchange(_ messages: [String]) throws -> [[String: Any]] {
        let input = Pipe(), output = Pipe()
        for message in messages {
            let size = withUnsafeBytes(of: UInt32(message.utf8.count).littleEndian) { Data($0) }
            try input.fileHandleForWriting.write(contentsOf: size + Data(message.utf8))
        }
        try input.fileHandleForWriting.close()
        MeetBridge.run(input: input.fileHandleForReading, output: output.fileHandleForWriting, dataDirectory: root)
        try output.fileHandleForWriting.close()
        var data = try output.fileHandleForReading.readToEnd() ?? Data()
        var replies: [[String: Any]] = []
        while data.count >= 4 {
            let length = data.prefix(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
            let body = Data(data.dropFirst(4).prefix(length))
            replies.append(try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any]))
            data = Data(data.dropFirst(4 + length))
        }
        return replies
    }

    func testBridgeWritesOnlyDuringARecording() throws {
        let audio = root.appendingPathComponent("audio/m1", isDirectory: true)
        let database = try DatabaseManager(url: root.appendingPathComponent("openwispr.sqlite"))
        try database.insertMeeting(Meeting(id: "m1", title: "Call", platform: .googleMeet, startedAt: 1, audioDir: audio.path))
        let now = EpochClock.nowMs()
        let message = #"{"call":"aaa","speech":[{"id":"1","name":"Ana","start":\#(now).4,"end":\#(now + 4_000)},{"id":"1","name":"Ana","start":5,"end":4},{"id":"","name":"","start":\#(now - 1_000),"end":\#(now + 9_000)}]}"#

        // The meeting is marked as recording, but nothing writes audio: a leftover from a crash.
        XCTAssertEqual(try exchange([message]).first?["recording"] as? Bool, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: audio.appendingPathComponent(MeetSpeakerNames.fileName).path))

        let store = try AudioChunkStore(directory: audio)
        try store.append([Float](repeating: 0.1, count: 80_000), channel: .remote, atMs: now)
        try store.closeAll()
        let replies = try exchange(["not json", message, "{}"])
        XCTAssertEqual(replies.map { $0["recording"] as? Bool }, [false, true, true], "a message that can't be read is not reported as saved")

        let speech = MeetSpeakerNames.speech(inAudioDirectory: audio)
        XCTAssertEqual(speech.map(\.name), ["Ana", ""])
        XCTAssertEqual(names([voice("A", 0, 5_000)], speech), ["A": "Ana"])

        try Data().write(to: MeetExtension.offMarker(in: root))
        XCTAssertTrue(try exchange([message]).isEmpty, "Turn Off ends a connection that is already open")
    }

    func testSetUpRepairAndTurnOff() throws {
        let bundled = root.appendingPathComponent("App/MeetExtension", isDirectory: true)
        try FileManager.default.createDirectory(at: bundled, withIntermediateDirectories: true)
        let manifest = bundled.appendingPathComponent("manifest.json")
        try Data(#"{"version":"1.0.0"}"#.utf8).write(to: manifest)
        func make(_ executable: String) -> MeetExtension {
            MeetExtension(
                folder: root.appendingPathComponent("Data/MeetExtension"), bundledFolder: bundled,
                chromeDirectory: root.appendingPathComponent("Chrome"), executable: URL(fileURLWithPath: executable)
            )
        }
        make("/A/OpenWispr").refresh()
        XCTAssertFalse(make("/A/OpenWispr").isSetUp, "launching the app must not connect Chrome by itself")

        try make("/A/OpenWispr").setUp()
        try Data(#"{"version":"1.1.0"}"#.utf8).write(to: manifest)
        let moved = make("/B/OpenWispr")
        moved.refresh()
        XCTAssertEqual(moved.installedVersion, "1.1.0")
        let written = try String(contentsOf: moved.registration, encoding: .utf8)
        XCTAssertTrue(written.contains("/B/OpenWispr") && written.contains(MeetExtension.origin))

        try moved.turnOff()
        XCTAssertFalse(moved.isSetUp)
        XCTAssertFalse(MeetBridge.runIfStartedByChrome(arguments: ["OpenWispr"]))
    }

    func testNamesKeepTheirJoiners() {
        for name in ["می\u{200c}شود", "Ana 👩\u{200d}💻"] {
            XCTAssertEqual(MeetSpeakerNames.cleaned(name), name)
        }
        for name in ["You\u{200d}", "\u{200c}", "Spea\u{200d}ker 2"] {
            XCTAssertNil(MeetSpeakerNames.cleaned(name), name)
        }
    }

    func testABadByteCostsOnlyItsLine() throws {
        let writer = try CAFWriter(url: root.appendingPathComponent("remote-00001.caf"))
        try writer.append([Float](repeating: 0.1, count: 160_000))
        try writer.close()
        let created = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: writer.url.path)[.creationDate] as? Date)
        let start = Int64(created.timeIntervalSince1970 * 1000)
        let line = try JSONEncoder().encode(said("1", "Ana", start + 1_000, start + 4_000))
        try (line + Data([0x0A, 0xC3, 0x0A]) + line).write(to: root.appendingPathComponent(MeetSpeakerNames.fileName))
        XCTAssertEqual(MeetSpeakerNames.speech(inAudioDirectory: root).count, 2)
    }
}
