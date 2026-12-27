import Foundation

/// One stretch of speech that Google Meet showed for one participant, in epoch milliseconds.
/// An entry with an empty `id` says only that the page was being watched during that time.
public struct MeetSpeech: Codable, Equatable, Sendable {
    public var call: String
    public var id: String
    public var name: String
    public var start: Int64
    public var end: Int64

    public init(call: String, id: String, name: String, start: Int64, end: Int64) {
        self.call = call
        self.id = id
        self.name = name
        self.start = start
        self.end = end
    }
}

/// Names separated voices from the speaking times that the Chrome extension recorded
/// beside the meeting's audio.
public enum MeetSpeakerNames {
    public static let fileName = "speakers.jsonl"

    /// A wrong name is worse than "Speaker 2", so a voice needs this much evidence.
    static let minimumAloneMs: Int64 = 3000
    static let minimumShareOfShownSpeech = 0.6
    static let minimumShareOfWatchedTime = 0.4
    private static let binMs: Int64 = 100

    // MARK: Reading

    /// Speech in meeting-audio time (0 = first saved sample), or nothing if it can't be placed.
    public static func speech(inAudioDirectory directory: URL) -> [MeetSpeech] {
        guard let text = try? String(contentsOf: directory.appendingPathComponent(fileName), encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        let entries = text.split(separator: "\n").compactMap { try? decoder.decode(MeetSpeech.self, from: Data($0.utf8)) }
        guard !entries.isEmpty else { return [] }
        return place(entries, on: chunks(in: directory))
    }

    struct Chunk: Equatable {
        let startedAt: Int64
        let durationMs: Int64
    }

    /// The saved audio skips time in which nothing was captured, so clock times are placed
    /// chunk by chunk, using the moment each chunk file was created.
    static func chunks(in directory: URL) -> [Chunk] {
        AudioChunkStore.chunkFiles(in: directory, channel: .remote).compactMap { url in
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let created = attributes[.creationDate] as? Date,
                  let bytes = (attributes[.size] as? NSNumber)?.int64Value else { return nil }
            let headerBytes = Int64(CAFWriter.dataSizeOffset) + 12
            let samples = max(0, bytes - headerBytes) / 2
            return Chunk(
                startedAt: Int64(created.timeIntervalSince1970 * 1000),
                durationMs: samples * 1000 / Int64(CAFWriter.sampleRate)
            )
        }
    }

    static func place(_ entries: [MeetSpeech], on chunks: [Chunk]) -> [MeetSpeech] {
        var placed: [MeetSpeech] = []
        var offset: Int64 = 0
        for chunk in chunks {
            for var entry in entries {
                let start = max(entry.start, chunk.startedAt)
                let end = min(entry.end, chunk.startedAt + chunk.durationMs)
                guard end > start else { continue }
                entry.start = start - chunk.startedAt + offset
                entry.end = end - chunk.startedAt + offset
                placed.append(entry)
            }
            offset += chunk.durationMs
        }
        return placed
    }

    // MARK: Naming

    /// Names each voice that has clear evidence. Other voices are left out.
    public static func names(for segments: [DiarizedSegment], speech: [MeetSpeech]) -> [String: String] {
        let shown = speech.filter { !$0.id.isEmpty }
        // Speech from two calls: there is no telling which one was recorded.
        guard Set(shown.map(\.call)).count == 1 else { return [:] }

        func bins(_ start: Int64, _ end: Int64) -> Range<Int64> {
            let first = max(0, start) / binMs
            return first..<max(first, end / binMs)
        }
        var talking: [Int64: Set<String>] = [:]
        for entry in shown {
            for bin in bins(entry.start, entry.end) { talking[bin, default: []].insert(entry.id) }
        }
        var watched = Set<Int64>()
        for entry in speech where entry.id.isEmpty { watched.formUnion(bins(entry.start, entry.end)) }

        var names: [String: String] = [:]
        for entry in shown {
            if let name = cleaned(entry.name) { names[entry.id] = name }
        }

        var result: [String: String] = [:]
        var owners: [String] = [] // participants already named, in order
        for cluster in SpeakerIdentificationService.orderedClusterIDs(in: segments) {
            var voiceBins = Set<Int64>()
            for segment in segments where segment.clusterID == cluster { voiceBins.formUnion(bins(segment.startMs, segment.endMs)) }

            var alone: [String: Int] = [:]
            var shownBins = 0
            for bin in voiceBins {
                guard let ids = talking[bin] else { continue }
                shownBins += 1
                if ids.count == 1, let id = ids.first { alone[id, default: 0] += 1 }
            }
            guard let (id, count) = alone.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }),
                  let name = names[id],
                  Int64(count) * binMs >= minimumAloneMs,
                  Double(count) >= Double(shownBins) * minimumShareOfShownSpeech,
                  Double(count) >= Double(voiceBins.intersection(watched).count) * minimumShareOfWatchedTime
            else { continue }

            if !owners.contains(id) { owners.append(id) }
            // Two participants can have the same name.
            let sameName = owners.filter { names[$0]?.caseInsensitiveCompare(name) == .orderedSame }
            let position = sameName.firstIndex(of: id) ?? 0
            result[cluster] = position == 0 ? name : "\(name) \(position + 1)"
        }
        return result
    }

    /// A participant chooses their own Meet name, so it can't be one of OpenWispr's own labels.
    static func cleaned(_ name: String) -> String? {
        let words = name
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.controlCharacters))
            .filter { !$0.isEmpty }
        let trimmed = String(words.joined(separator: " ").prefix(80))
        guard !trimmed.isEmpty else { return nil }
        let reserved = #"^(you|me|remote|(room )?speaker \d+)$"#
        guard trimmed.range(of: reserved, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        return trimmed
    }
}
