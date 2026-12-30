import SQLite3
import XCTest
@testable import OpenWisprCore
@testable import OpenWisprKit

final class MCPServerTests: XCTestCase {
    private var folder: URL!
    private var url: URL { folder.appendingPathComponent("openwispr.sqlite") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func fill() throws {
        let database = try DatabaseManager(url: url)
        let march = Int64(1_772_366_400_000) // 2026-03-01T12:00:00Z
        for (id, title, start) in [("a", "Pricing", march), ("b", "Launch\n> not a quote", march + 30 * 86_400_000)] {
            _ = try database.insertMeeting(Meeting(id: id, title: title, platform: .zoom, startedAt: start, endedAt: start + 600_000, status: .completed))
        }
        try database.setSummary(meetingID: "a", summary: MeetingSummary(decisions: ["Raise in April"], actions: ["Ben writes to customers"]), source: .localQwen)
        try database.insertTurns((0..<5).map { index in
            Turn(id: "t\(index)", meetingID: "a", channel: .remote, speakerName: "Anna", startMs: Int64(index) * 1000, endMs: Int64(index) * 1000 + 900, text: "price line \(index)\nsecond")
        })
        try database.insertDictation(Dictation(text: "Remind me about the invoice", createdAt: march))
        try database.close()
    }

    private static let initialize = #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#

    /// A server that has had its handshake.
    private func server(_ access: MCPServer.Access = .init(meetings: true)) -> MCPServer {
        server { access }
    }

    private func server(_ access: @escaping () -> MCPServer.Access) -> MCPServer {
        let server = MCPServer(databaseURL: url, access: access)
        _ = server.handle(Self.initialize)
        return server
    }

    private func send(_ server: MCPServer, _ method: String, _ params: [String: Any] = [:]) throws -> [String: Any] {
        let request: [String: Any] = ["jsonrpc": "2.0", "id": 7, "method": method, "params": params]
        let line = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        return try parse(server.handle(line))
    }

    private func parse(_ reply: String?) throws -> [String: Any] {
        let reply = try XCTUnwrap(reply)
        XCTAssertFalse(reply.contains("\n"), "One message, one line")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
    }

    private func code(_ reply: [String: Any]) -> Int? { (reply["error"] as? [String: Any])?["code"] as? Int }

    private func call(_ name: String, _ arguments: [String: Any] = [:], on server: MCPServer? = nil) throws -> (text: String, isError: Bool) {
        let reply = try send(server ?? self.server(), "tools/call", ["name": name, "arguments": arguments])
        let result = try XCTUnwrap(reply["result"] as? [String: Any], "\(reply)")
        let content = try XCTUnwrap(result["content"] as? [[String: String]])
        return (try XCTUnwrap(content.first?["text"]), try XCTUnwrap(result["isError"] as? Bool))
    }

    private func toolNames(_ server: MCPServer) throws -> [String] {
        let result = try XCTUnwrap(try send(server, "tools/list")["result"] as? [String: Any])
        return try XCTUnwrap(result["tools"] as? [[String: Any]]).compactMap { $0["name"] as? String }
    }

    func testHandshake() throws {
        for (asked, answered) in [("2025-11-25", "2025-11-25"), ("2025-06-18", "2025-06-18"), ("1999-01-01", "2025-11-25")] {
            let result = try XCTUnwrap(try send(server(), "initialize", ["protocolVersion": asked])["result"] as? [String: Any])
            XCTAssertEqual(result["protocolVersion"] as? String, answered)
            XCTAssertNotNil((result["capabilities"] as? [String: Any])?["tools"])
        }
        XCTAssertNil(server().handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        XCTAssertNil(server().handle(#"{"jsonrpc":"2.0","id":1,"result":{}}"#))
        XCTAssertNil(server().handle(""))
        XCTAssertNotNil(try send(server(), "ping")["result"])
    }

    func testRevisionWithoutHandshake() throws {
        let meta: [String: Any] = ["io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [String: Any]()]
        for method in ["server/discover", "tools/list"] {
            let result = try XCTUnwrap(try send(server(), method, ["_meta": meta])["result"] as? [String: Any])
            XCTAssertEqual(result["resultType"] as? String, "complete")
            XCTAssertEqual(result["ttlMs"] as? Int, 0)
            XCTAssertEqual(result["cacheScope"] as? String, "private")
        }
        XCTAssertEqual(code(try send(server(), "ping", ["_meta": meta])), -32601)
        XCTAssertEqual(code(try send(server(), "tools/list", ["_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28"]])), -32602)
        XCTAssertEqual(code(try send(server(), "tools/list", ["_meta": ["io.modelcontextprotocol/protocolVersion": "1900-01-01"]])), -32022)
    }

    func testBadInput() throws {
        try fill()
        XCTAssertEqual(code(try parse(server().handle("{nonsense"))), -32700)
        XCTAssertEqual(code(try parse(server().handle("[]"))), -32600)
        XCTAssertEqual(code(try parse(server().handle(#"{"id":1,"method":"ping"}"#))), -32600)
        XCTAssertEqual(code(try send(server(), "resources/list")), -32601)
        XCTAssertEqual(code(try send(server(), "tools/call", ["name": "delete_meeting"])), -32602)
        XCTAssertEqual(code(try send(server(), "tools/call", ["name": "list_meetings", "arguments": "all"])), -32602)
        for (name, arguments): (String, [String: Any]) in [
            ("search_meetings", [:]),
            ("search_meetings", ["query": 3]),
            ("list_meetings", ["limit": 0]),
            ("list_meetings", ["limit": true]),
            ("list_meetings", ["limit": 1.5]),
            ("list_meetings", ["from": "last week"]),
            ("list_meetings", ["from": "2026-02-30"]),
            ("list_meetings", ["after": "2026-03-01"]),
            ("read_meeting", ["id": "nope"])
        ] {
            XCTAssertTrue(try call(name, arguments).isError, "\(name) \(arguments)")
        }
    }

    func testTools() throws {
        try fill()
        let all = try call("list_meetings").text.split(separator: "\n")
        XCTAssertEqual(all.count, 2)
        XCTAssertTrue(all[0].contains("\"Launch > not a quote\""), "Newest first, and a title stays on its line")
        XCTAssertTrue(try call("list_meetings", ["to": "2026-03-02T00:00:00Z"]).text.hasSuffix("id a"))
        XCTAssertTrue(try call("list_meetings", ["from": "2026-03-02"]).text.hasSuffix("id b"))
        XCTAssertTrue(try call("list_meetings", ["limit": 1]).text.contains("Older meetings not shown: 1"))

        let found = try call("search_meetings", ["query": "prices", "limit": 1]).text
        XCTAssertTrue(found.contains("> [00:0") && found.contains("Anna: price line") && found.contains("id a"), found)

        // Five lines of summary and heading come before the transcript.
        let first = try call("read_meeting", ["id": "a", "limit": 7]).text
        XCTAssertTrue(first.contains("> - Raise in April"))
        XCTAssertTrue(first.contains("> [00:00] Anna: price line 0 second"))
        XCTAssertTrue(first.contains("Lines 1 to 7 of 10") && first.contains("offset 7"), first)
        XCTAssertFalse(first.contains("price line 2"))
        let rest = try call("read_meeting", ["id": "a", "offset": 7]).text
        XCTAssertTrue(rest.contains("Lines 8 to 10 of 10"))
        XCTAssertFalse(rest.contains("More follows") || rest.contains("Raise in April"))
        XCTAssertTrue(try call("read_meeting", ["id": "a", "offset": 90]).text.contains("only 10 lines"))

        XCTAssertTrue(try call("list_action_items").text.contains("> - Ben writes to customers"))
        XCTAssertEqual(try call("list_action_items", ["from": "2026-03-20"]).text, "No action items in this range.")
    }

    func testBothSwitches() throws {
        try fill()
        let off = server(.init())
        XCTAssertEqual(try toolNames(off), [])
        let refused = try call("list_meetings", on: off)
        XCTAssertTrue(refused.isError)
        XCTAssertEqual(refused.text, "Turn on Connections in OpenWispr Settings")

        XCTAssertFalse(try toolNames(server()).contains("search_dictations"))
        XCTAssertEqual(code(try send(server(), "tools/call", ["name": "search_dictations"])), -32602)
        let both = server(.init(meetings: true, dictations: true))
        XCTAssertTrue(try toolNames(both).contains("search_dictations"))
        XCTAssertTrue(try call("search_dictations", ["query": "INVOICE"], on: both).text.contains("> Remind me about the invoice"))
        XCTAssertEqual(try call("search_dictations", ["query": "nothing"], on: both).text, "No dictations match.")

    }

    func testSwitchesComeFromSavedPreferencesOnly() {
        let domain = "mcp-tests-\(UUID().uuidString)"
        func set(_ key: String, _ value: CFPropertyList?) {
            CFPreferencesSetValue(key as CFString, value, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        defer {
            set("mcp.enabled", nil)
            set("mcp.dictations", nil)
        }
        func access(_ environment: [String: String] = [:]) -> MCPServer.Access {
            MCPServer.currentAccess(environment: environment, domain: domain)
        }
        XCTAssertEqual(access(), .init())
        set("mcp.dictations", true as CFBoolean)
        XCTAssertEqual(access(), .init(), "Dictations need the first switch too")
        set("mcp.enabled", true as CFBoolean)
        XCTAssertEqual(access(), .init(meetings: true, dictations: true))
        set("mcp.enabled", "yes" as CFString)
        XCTAssertEqual(access(), .init(), "A value that is not a switch is off")

        // Command-line arguments and registered values do not count.
        UserDefaults.standard.register(defaults: ["mcp.enabled": true])
        XCTAssertEqual(access(), .init())

        // The test override needs a data folder that is not the user's own.
        let granted = ["OPEN_WISPR_MCP_ACCESS": "dictations"]
        XCTAssertEqual(access(granted), .init())
        XCTAssertEqual(access(granted.merging(["OPEN_WISPR_DATA_DIR": folder.path]) { $1 }), .init(meetings: true, dictations: true))
        let own = DatabaseManager.standardDataDirectory().path
        for path in [own, own + "/", own.uppercased()] {
            XCTAssertEqual(access(granted.merging(["OPEN_WISPR_DATA_DIR": path]) { $1 }), .init(), path)
        }
    }

    func testPermissionIsCheckedAgainBeforeAReplyLeaves() throws {
        try fill()
        for (name, later) in [("list_meetings", MCPServer.Access()), ("search_dictations", .init(meetings: true))] {
            var checks = 0
            let server = server {
                checks += 1
                return checks == 1 ? .init(meetings: true, dictations: true) : later
            }
            let reply = try call(name, on: server)
            XCTAssertTrue(reply.isError, name)
            XCTAssertEqual(reply.text, MCPServer.offMessage)
        }
    }

    func testRequestsThatAreMalformedOrTooEarlyAreRefused() throws {
        let fresh = MCPServer(databaseURL: url, access: { .init(meetings: true) })
        for method in ["tools/list", "tools/call"] {
            XCTAssertEqual(code(try send(fresh, method)), -32600, "Before initialize")
        }
        XCTAssertNotNil(try send(fresh, "ping")["result"])
        XCTAssertEqual(code(try send(fresh, "server/discover")), -32602)
        for id in ["true", "1.5", "null", "{}"] {
            XCTAssertEqual(code(try parse(fresh.handle(#"{"jsonrpc":"2.0","method":"ping","id":\#(id)}"#))), -32600, id)
        }
        XCTAssertNotNil(try parse(fresh.handle(#"{"jsonrpc":"2.0","method":"ping","id":"a"}"#))["result"])
    }

    func testNothingElseCanReachTheClient() throws {
        let client = Pipe(), errors = Pipe()
        let output = dup(client.fileHandleForWriting.fileDescriptor)
        defer { close(output) }
        XCTAssertNil(MCPServer.isolate(output: output, errors: -1))
        let protocolOnly = try XCTUnwrap(MCPServer.isolate(output: output, errors: errors.fileHandleForWriting.fileDescriptor))
        defer { close(protocolOnly) }
        XCTAssertGreaterThan(protocolOnly, 2)
        XCTAssertEqual(write(output, "stray", 5), 5)
        XCTAssertEqual(write(protocolOnly, "reply", 5), 5)
        XCTAssertEqual(String(decoding: errors.fileHandleForReading.availableData, as: UTF8.self), "stray")
        XCTAssertEqual(String(decoding: client.fileHandleForReading.availableData, as: UTF8.self), "reply")
    }

    /// Follows the note at the end of each page.
    private func allPages(_ name: String, _ arguments: [String: Any], on server: MCPServer? = nil) throws -> [String] {
        var arguments = arguments, pages: [String] = []
        while pages.count < 100 {
            let reply = try call(name, arguments, on: server)
            XCTAssertFalse(reply.isError, reply.text)
            XCTAssertLessThanOrEqual(reply.text.utf8.count, MCPServer.replyBytes)
            pages.append(reply.text)
            guard let note = reply.text.range(of: #"offset \d+ and version "[0-9a-f]+""#, options: .regularExpression) else { break }
            let words = reply.text[note].split(separator: " ")
            arguments["offset"] = Int(words[1])
            arguments["version"] = words[4].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return pages
    }

    func testEveryReplyStaysWithinTheLimitAndLosesNothing() throws {
        try fill()
        let database = try DatabaseManager(url: url)
        let long = String(repeating: "é", count: 40_000)
        try database.setSummary(meetingID: "a", summary: MeetingSummary(actions: [long, "last action"]), source: .localQwen)
        try database.replaceTurns(meetingID: "a", with: [Turn(id: "long", meetingID: "a", channel: .remote, speakerName: "Anna", startMs: 0, endMs: 1, text: "price " + long)])
        try database.insertDictation(Dictation(text: long))
        try database.close()
        let both = server(.init(meetings: true, dictations: true))
        func count(_ pages: [String]) -> Int { pages.joined().filter { $0 == "é" }.count }

        let meeting = try allPages("read_meeting", ["id": "a"])
        XCTAssertGreaterThan(meeting.count, 1)
        XCTAssertEqual(count(meeting), 80_000)
        XCTAssertEqual(count(try allPages("list_action_items", [:])), 40_000)
        XCTAssertEqual(count(try allPages("search_meetings", ["query": "price"])), 40_000)
        XCTAssertEqual(count(try allPages("search_dictations", [:], on: both)), 40_000)
    }

    func testAChangedTranscriptStopsThePaging() throws {
        try fill()
        let first = try call("read_meeting", ["id": "a", "limit": 2]).text
        let version = try XCTUnwrap(first.split(separator: "\"").dropLast().last).description
        XCTAssertFalse(try call("read_meeting", ["id": "a", "offset": 2, "version": version]).isError)
        let database = try DatabaseManager(url: url)
        try database.replaceTurns(meetingID: "a", with: [Turn(id: "new", meetingID: "a", channel: .you, speakerName: "You", startMs: 0, endMs: 1, text: "Rewritten")])
        try database.close()
        let reply = try call("read_meeting", ["id": "a", "offset": 2, "version": version])
        XCTAssertTrue(reply.isError)
        XCTAssertTrue(reply.text.contains("The transcript changed"), reply.text)
    }

    func testOneTransactionForEachLogicalRead() throws {
        try fill()
        // A read-only manager has a single reader, so the trace sees everything that follows.
        let database = try DatabaseManager(readOnly: url)
        defer { try? database.close() }
        final class Log: @unchecked Sendable { var statements: [String] = [] }
        let log = Log()
        try database.dbPool.read { db in db.trace { log.statements.append("\($0)") } }
        func transactions(_ read: () throws -> Void) rethrows -> Int {
            log.statements = []
            try read()
            return log.statements.filter { $0.hasPrefix("BEGIN") }.count
        }
        XCTAssertEqual(try transactions { XCTAssertEqual(try database.passages(around: "t2", count: 1).count, 3) }, 1)
        XCTAssertEqual(try transactions { XCTAssertEqual(try database.meetingWithTurns(id: "a")?.turns.count, 5) }, 1)
    }

    func testNegativeContextAndIndexRepair() throws {
        try fill()
        let database = try DatabaseManager(url: url)
        defer { try? database.close() }
        XCTAssertEqual(try database.passages(around: "t2", count: -1).map(\.turnID), ["t2"])
        try database.dbPool.write { try $0.execute(sql: "INSERT INTO turns_fts(turns_fts) VALUES ('delete-all')") }
        XCTAssertEqual(try database.searchPassages("price"), [])
        try database.rebuildFTSIndex()
        XCTAssertEqual(try database.searchPassages("price").count, 5)
    }

    func testTheAppKeepsItsWALFilesSoThatAReaderCanOpen() throws {
        let app = try DatabaseManager(url: url)
        try app.dbPool.write { db in
            var keep: CInt = -1 // asks without changing
            XCTAssertEqual(sqlite3_file_control(db.sqliteConnection, nil, SQLITE_FCNTL_PERSIST_WAL, &keep), SQLITE_OK)
            XCTAssertEqual(keep, 1)
        }
        try app.insertDictation(Dictation(text: "kept"))
        try app.close()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path + "-wal"))
        let both = server(.init(meetings: true, dictations: true))
        XCTAssertTrue(try call("search_dictations", on: both).text.contains("> kept"))
    }

    func testADatabaseThatCannotBeOpenedSaysWhatToDo() throws {
        try Data(repeating: 7, count: 4096).write(to: url)
        let reply = try call("list_meetings")
        XCTAssertTrue(reply.isError)
        XCTAssertEqual(reply.text, MCPServer.openMessage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + "-wal"), "The server makes no files")
    }

    func testReadingLeavesTheDatabaseAlone() throws {
        XCTAssertTrue(try call("list_meetings").isError, "No database yet")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "And none is made")
        try fill()
        // Recent writes live in the `-wal` file, so the database is both files.
        func contents() throws -> [Data] { [try Data(contentsOf: url), try Data(contentsOf: URL(fileURLWithPath: url.path + "-wal"))] }
        let before = try contents()
        XCTAssertFalse(try call("list_meetings").isError)
        XCTAssertFalse(try call("search_meetings", ["query": "price"]).isError)
        XCTAssertFalse(try call("read_meeting", ["id": "a"]).isError)
        XCTAssertEqual(try contents(), before)
        let reader = try DatabaseManager(readOnly: url)
        defer { try? reader.close() }
        XCTAssertEqual(reader.appliedSchemaVersion, SchemaMigrations.currentVersion)
        XCTAssertThrowsError(try reader.deleteAllDictations())
    }

    func testReadsWhileTheAppHasItOpen() throws {
        try fill()
        let app = try DatabaseManager(url: url)
        defer { try? app.close() }
        try app.insertDictation(Dictation(text: "written just now"))
        let both = server(.init(meetings: true, dictations: true))
        XCTAssertTrue(try call("search_dictations", ["query": "just now"], on: both).text.contains("written just now"))
    }

    func testAnOlderOrNewerSchemaIsAReadableError() throws {
        try fill()
        for (version, word) in [(SchemaMigrations.currentVersion + 1, "newer"), (SchemaMigrations.currentVersion - 1, "older")] {
            let database = try DatabaseManager(url: url, migrations: [])
            try database.dbPool.write { try $0.execute(sql: "PRAGMA user_version = \(version)") }
            try database.close()
            let reply = try call("list_meetings")
            XCTAssertTrue(reply.isError)
            XCTAssertTrue(reply.text.contains(word), reply.text)
        }
    }

    func testSetupTextIsQuoted() throws {
        let path = "/Apps/Someone's \"Tools\"/OpenWispr.app/Contents/MacOS/OpenWispr"
        XCTAssertEqual(
            MCPServer.claudeCodeCommand(executable: path),
            "claude mcp add --scope user openwispr -- '/Apps/Someone'\\''s \"Tools\"/OpenWispr.app/Contents/MacOS/OpenWispr' mcp"
        )
        let json = try parse(MCPServer.jsonConfiguration(executable: path).replacingOccurrences(of: "\n", with: ""))
        let server = try XCTUnwrap((json["mcpServers"] as? [String: Any])?["openwispr"] as? [String: Any])
        XCTAssertEqual(server["command"] as? String, path)
        XCTAssertEqual(server["args"] as? [String], ["mcp"])
    }

    func testADayWhoseMidnightIsSkippedIsAccepted() throws {
        try fill()
        let zone = NSTimeZone.default
        defer { NSTimeZone.default = zone }
        NSTimeZone.default = TimeZone(identifier: "America/Santiago")!
        for key in ["from", "to"] {
            let reply = try call("list_meetings", [key: "2026-09-06"])
            XCTAssertFalse(reply.isError, reply.text)
        }
    }

    func testAQuoteJoinedToALetterCannotBreakTheSearch() throws {
        let database = try DatabaseManager(url: folder.appendingPathComponent("quote.sqlite"))
        defer { try? database.close() }
        XCTAssertFalse(DatabaseManager.searchWords(in: "\u{0D4E}\" hello").contains { $0.unicodeScalars.contains("\"") })
        XCTAssertNoThrow(try database.searchPassages("\u{0D4E}\" hello"))
    }
}
