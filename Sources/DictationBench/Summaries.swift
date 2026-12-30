import Foundation
import OpenWisprCore
import OpenWisprKit

// Summarizes the made-up meetings in Bench/meetings with the installed model and compares the result
// with their answer keys.
//
//   Scripts/bench.sh summaries [01 02 …] [-v]
//
// "-v" prints every line of every summary. "Not in the key" lines are not always wrong: read them.

private struct Key: Decodable {
    struct Item: Decodable { let owner: String?, text: String, time: String?, must: [[String]] }
    struct Wrong: Decodable { let why: String, all: [String] }
    let decisions: [Item], actions: [Item], wrong: [Wrong]
}

private func milliseconds(_ clock: Substring) -> Int64 {
    clock.split(separator: ":").reduce(0) { $0 * 60 + (Int64($1) ?? 0) } * 1000
}

func benchSummaries(_ arguments: [String]) async throws {
    let folder = URL(fileURLWithPath: "Bench/meetings")
    let chosen = arguments.filter { Int($0) != nil }
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".txt") }
        .map { String($0.dropLast(4)) }.filter { chosen.isEmpty || chosen.contains($0) }.sorted()
    let data = FileManager.default.temporaryDirectory.appendingPathComponent("summaries-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: data) }
    let database = try DatabaseManager(url: data.appendingPathComponent("bench.sqlite"))
    let summarizer = MeetingSummarizer(generator: SteppedGenerator(MLXQwenCleaner(), thinking: true))
    var found = 0, expected = 0, owners = 0, actions = 0, wrong = 0, extra = 0, links = 0, linked = 0
    for name in names {
        let lines = try String(contentsOf: folder.appendingPathComponent(name + ".txt"), encoding: .utf8).split(separator: "\n")
        let key = try JSONDecoder().decode(Key.self, from: Data(contentsOf: folder.appendingPathComponent(name + ".json")))
        let spoken = lines.dropFirst().compactMap { $0.wholeMatch(of: /\[([\d:]+)\] ([^:]+): (.+)/)?.output }
        let starts = spoken.map { milliseconds($0.1) }
        let meeting = Meeting(id: name, title: String(lines[0].dropFirst(2)), platform: .manual, startedAt: 1_790_000_000_000,
                              endedAt: 1_790_000_000_000 + (starts.last ?? 0) + 5000, status: .completed)
        let turns = spoken.enumerated().map { index, line in
            Turn(meetingID: name, channel: line.2 == "You" ? .you : .remote, speakerName: String(line.2), startMs: starts[index],
                 endMs: index + 1 < starts.count ? starts[index + 1] : starts[index] + 5000, text: String(line.3))
        }
        _ = try database.insertMeeting(meeting)
        try database.insertTurns(turns)
        let began = Date()
        let summary = try await summarizer.summarize(meeting: meeting, turns: turns).summary
        print("\n\(name) \(meeting.title): \(turns.count) passages, \(Int(Date().timeIntervalSince(began))) s")
        if arguments.contains("-v") { print(summary.flattenedText) }

        var used = Set<String>()
        func line(for item: Key.Item, in lines: [String]) -> String? {
            let fits = lines.filter { line in item.must.allSatisfy { $0.contains { line.localizedCaseInsensitiveContains($0) } } }
            return fits.first { !used.contains($0) } ?? fits.first
        }
        for (kind, items, lines) in [("decision", key.decisions, summary.decisions), ("action", key.actions, summary.actions)] {
            for item in items {
                expected += 1
                guard let match = line(for: item, in: lines) else { print("  missed \(kind): \(item.owner.map { $0 + ": " } ?? "")\(item.text)"); continue }
                found += 1
                used.insert(match)
                guard let owner = item.owner, let time = item.time else { continue }
                actions += 1
                if match.localizedCaseInsensitiveContains(owner) { owners += 1 } else { print("  wrong owner, should be \(owner): \(match)") }
                linked += 1
                let place = try database.searchPassages(match, meetingID: name, limit: 1).first
                if let place, abs(place.startMs - milliseconds(time[...])) <= 30_000 { links += 1 } else {
                    print("  link goes to \(place.map { "\($0.startMs / 1000) s" } ?? "nothing"), should be \(time): \(match)")
                }
            }
        }
        for line in summary.decisions + summary.actions {
            for mistake in key.wrong where mistake.all.allSatisfy({ line.localizedCaseInsensitiveContains($0) }) {
                wrong += 1
                print("  MISTAKE (\(mistake.why)): \(line)")
            }
            if !used.contains(line) { extra += 1; print("  not in the key: \(line)") }
        }
    }
    print("\nfound \(found) of \(expected), owner right \(owners) of \(actions), mistakes \(wrong), not in the key \(extra), link right \(links) of \(linked)")
}
