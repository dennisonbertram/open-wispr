import XCTest
@testable import OpenWisprCore

final class VoiceLevelsTests: XCTestCase {
    private func turn(_ name: String, _ start: Int64, _ end: Int64) -> Turn {
        Turn(meetingID: "m", channel: name == "You" ? .you : .remote, speakerName: name, startMs: start, endMs: end, text: "Hello")
    }

    func testLevelsAreMeasuredFourTimesASecondWhateverTheBufferSize() {
        let loud = [Float](repeating: 0.25, count: 16_000)
        var whole = VoiceLevels(), pieces = VoiceLevels()
        whole.append(loud + [Float](repeating: 0, count: 16_000), channel: .you)
        for start in stride(from: 0, to: 16_000, by: 1_000) { pieces.append(Array(loud[start..<start + 1_000]), channel: .you) }
        pieces.append([Float](repeating: 0, count: 16_000), channel: .you)
        XCTAssertEqual(whole.you.count, 8)
        XCTAssertEqual(whole.you, pieces.you)
        XCTAssertGreaterThan(whole.you[0], 200)
        XCTAssertEqual(whole.you.suffix(4), [0, 0, 0, 0])
        XCTAssertEqual(whole.durationMs, 2_000)
    }

    func testMapPutsEachVoiceAtItsTimeWithYouFirst() {
        let turns = [turn("Maya", 0, 30_000), turn("You", 30_000, 40_000), turn("Sam", 40_000, 60_000)]
        for levels in [nil, VoiceLevels(you: .init(repeating: 200, count: 240), remote: .init(repeating: 200, count: 240))] {
            let map = VoiceMap(turns: turns, levels: levels)
            XCTAssertEqual(map.people, ["You", "Maya", "Sam"])
            XCTAssertEqual(map.durationMs, 60_000)
            for (step, person) in [(64, 1), (149, 0), (213, 2)] {
                let voices = map.voices[step]
                XCTAssertEqual(voices.indices.max { voices[$0] < voices[$1] }, person)
            }
        }
    }

    func testMapHandlesNothingAndTooManyPeople() {
        XCTAssertEqual(VoiceMap(turns: [], levels: nil), VoiceMap())
        XCTAssertEqual(VoiceMap(dictations: []), VoiceMap())
        XCTAssertEqual(VoiceMap(live: VoiceLevels()).voices.count, VoiceMap.steps)
        // One very short turn, and a turn that ends after the audio.
        _ = VoiceMap(turns: [turn("You", 5, 6)], levels: VoiceLevels(you: [9], remote: []))
        _ = VoiceMap(turns: [turn("You", 0, 90_000)], levels: VoiceLevels(you: [9, 9], remote: []))
        let crowd = VoiceMap(turns: (0..<6).map { turn("Person \($0)", Int64($0) * 1_000, Int64($0) * 1_000 + 900) }, levels: nil)
        XCTAssertEqual(crowd.person(named: "Person 5"), VoiceMap.maxPeople - 1)
        XCTAssertNil(crowd.person(named: "You"))
    }

    func testLevelsAreMeasuredFromSavedAudioAndDeletedWithTheMeeting() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try DatabaseManager(url: root.appendingPathComponent("db.sqlite"))
        let store = try AudioChunkStore(directory: root.appendingPathComponent("audio", isDirectory: true))
        try store.append([Float](repeating: 0.25, count: 16_000), channel: .remote, atMs: 0)
        try store.closeAll()
        _ = try database.insertMeeting(Meeting(id: "m", title: "Sync", platform: .zoom, startedAt: 0, endedAt: 1_000, status: .completed, audioDir: store.directory.path))

        XCTAssertTrue(VoiceLevels.saveMissing(database: database))
        XCTAssertEqual(try database.voiceLevels(meetingID: "m")?.remote.count, 4)
        XCTAssertFalse(VoiceLevels.saveMissing(database: database), "Measured once")

        try database.deleteMeeting(id: "m")
        XCTAssertNil(try database.voiceLevels(meetingID: "m"))
    }

    func testAPendantMeetingHasAVoiceMap() {
        let turn = Turn(meetingID: "m", channel: .remote, speakerName: "Speaker 1", startMs: 0, endMs: 60_000, text: "Hello")
        let map = VoiceMap(turns: [turn], levels: VoiceLevels(you: [UInt8](repeating: 200, count: 600), remote: []))
        XCTAssertGreaterThan(map.voices.map { $0.max() }.max() ?? 0, 0.5)
    }
}
