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

    private func server(_ access: MCPServer.Access = .init(meetings: true)) -> MCPServer {
        MCPServer(databaseURL: url, access: { access })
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

        let first = try call("read_meeting", ["id": "a", "limit": 2]).text
        XCTAssertTrue(first.contains("> - Raise in April"))
        XCTAssertTrue(first.contains("> [00:00] Anna: price line 0 second"))
        XCTAssertTrue(first.contains("passages 1 to 2 of 5") && first.contains("offset 2"), first)
        XCTAssertFalse(first.contains("price line 2"))
        let rest = try call("read_meeting", ["id": "a", "offset": 2]).text
        XCTAssertTrue(rest.contains("passages 3 to 5 of 5"))
        XCTAssertFalse(rest.contains("More follows") || rest.contains("Raise in April"))
        XCTAssertTrue(try call("read_meeting", ["id": "a", "offset": 9]).text.contains("only 5 passages"))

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

        // The switches, read at every request.
        let suite = "mcp-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func access() -> MCPServer.Access { MCPServer.currentAccess(environment: [:], defaults: defaults) }
        XCTAssertEqual(access(), .init())
        defaults.set(true, forKey: "mcp.dictations")
        XCTAssertEqual(access(), .init(), "Dictations need the first switch too")
        defaults.set(true, forKey: "mcp.enabled")
        XCTAssertEqual(access(), .init(meetings: true, dictations: true))
        // The test override counts only beside a data folder of its own.
        XCTAssertEqual(MCPServer.currentAccess(environment: ["OPEN_WISPR_MCP_ACCESS": "off"], defaults: defaults), access())
        XCTAssertEqual(MCPServer.currentAccess(environment: ["OPEN_WISPR_MCP_ACCESS": "off", "OPEN_WISPR_DATA_DIR": "/x"], defaults: defaults), .init())
    }

    func testReadingLeavesTheDatabaseAlone() throws {
        XCTAssertTrue(try call("list_meetings").isError, "No database yet")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "And none is made")
        try fill()
        let before = try Data(contentsOf: url)
        XCTAssertFalse(try call("list_meetings").isError)
        XCTAssertFalse(try call("search_meetings", ["query": "price"]).isError)
        XCTAssertFalse(try call("read_meeting", ["id": "a"]).isError)
        XCTAssertEqual(try Data(contentsOf: url), before)

        // A database with nothing beside it, as after a restore.
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        let alone = try Data(contentsOf: url)
        XCTAssertFalse(try call("list_meetings").isError)
        XCTAssertEqual(try Data(contentsOf: url), alone)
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
}
