import GRDB
import XCTest
@testable import OpenWisprCore
@testable import OpenWisprKit

final class PassageSearchTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("passages-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func fill(_ database: DatabaseManager) throws {
        for (id, title, start) in [("a", "Pricing", Int64(1000)), ("b", "Launch", 9000)] {
            _ = try database.insertMeeting(Meeting(id: id, title: title, platform: .manual, startedAt: start, status: .completed))
        }
        let lines = [("a", "Anna", "We decided to raise the price in March."), ("a", "Ben", "Fine by me."), ("a", "Anna", "Ben writes to the customers."), ("b", "Cleo", "The launch moves to Thursday.")]
        try database.insertTurns(lines.enumerated().map { index, line in
            Turn(id: "t\(index)", meetingID: line.0, channel: .remote, speakerName: line.1, startMs: Int64(index) * 1000, endMs: Int64(index) * 1000 + 900, text: line.2)
        })
    }

    func testFindsPassagesByMeaningfulWords() throws {
        let database = try DatabaseManager(url: folder.appendingPathComponent("db.sqlite"))
        try fill(database)
        XCTAssertEqual(try database.searchPassages("What did we decide about prices?").first?.turnID, "t0", "Other forms of a word match")
        XCTAssertEqual(try database.searchPassages("What did Cleo say?").map(\.turnID), ["t3"], "A speaker's name counts")
        XCTAssertEqual(try database.searchPassages("price customers launch", meetingID: "b").map(\.turnID), ["t3"])
        XCTAssertEqual(try database.searchPassages("price launch", to: 5000).map(\.turnID), ["t0"])
        XCTAssertEqual(try database.searchPassages("what was that about?"), [], "No word worth searching for")
        XCTAssertNoThrow(try database.searchPassages("\"price\" OR (NEAR* - C++ ' '' text:"), "Nothing typed is search syntax")
        XCTAssertEqual(try database.passages(around: "t1", count: 1).map(\.turnID), ["t0", "t1", "t2"])
    }

    func testIndexFollowsEveryChange() throws {
        let database = try DatabaseManager(url: folder.appendingPathComponent("db.sqlite"))
        try fill(database)
        _ = try database.renameSpeaker(meetingID: "a", from: "Anna", to: "Maria")
        XCTAssertEqual(try database.searchPassages("Maria").count, 2)
        XCTAssertEqual(try database.searchPassages("Anna"), [])
        try database.replaceTurns(meetingID: "a", with: [Turn(id: "n", meetingID: "a", channel: .you, speakerName: "You", startMs: 0, endMs: 1, text: "Budget")])
        XCTAssertEqual(try database.searchPassages("price"), [])
        XCTAssertEqual(try database.searchPassages("budget").map(\.turnID), ["n"])
        try database.deleteMeeting(id: "a")
        XCTAssertEqual(try database.searchPassages("budget"), [])
        try database.dbPool.write { try $0.execute(sql: "INSERT INTO turns_fts(turns_fts, rank) VALUES ('integrity-check', 1)") }
    }

    func testUpgradeIndexesOldMeetingsAndKeepsABackup() throws {
        let url = folder.appendingPathComponent("db.sqlite")
        let old = try DatabaseManager(url: url, migrations: SchemaMigrations.all.filter { $0.version < 5 })
        try fill(old)
        try old.close()
        let database = try DatabaseManager(url: url)
        XCTAssertEqual(database.appliedSchemaVersion, 5)
        XCTAssertEqual(try database.searchPassages("raise price").first?.turnID, "t0")
        XCTAssertTrue(FileManager.default.fileExists(atPath: DatabaseManager.backupURL(for: url, oldSchemaVersion: 4).path))
    }
}
