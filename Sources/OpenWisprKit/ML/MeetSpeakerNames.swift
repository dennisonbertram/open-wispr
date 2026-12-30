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
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(fileName)) else { return [] }
        let decoder = JSONDecoder()
        let entries = data.split(separator: 0x0A).compactMap { try? decoder.decode(MeetSpeech.self, from: Data($0)) }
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

    /// Names each voice that has clear evidence. Other voices are left out. `savedNames` are the
    /// voices that already have a name, by cluster.
    public static func names(
        for segments: [DiarizedSegment],
        speech: [MeetSpeech],
        savedNames: [String: String] = [:]
    ) -> [String: String] {
        let shown = speech.filter { !$0.id.isEmpty }
        // Speech from two calls: there is no telling which one was recorded.
        guard Set(shown.map(\.call)).count == 1 else { return [:] }
        var participantNames: [String: String] = [:]
        for entry in shown {
            if let name = cleaned(entry.name) { participantNames[entry.id] = name }
        }

        let clusters = SpeakerIdentificationService.orderedClusterIDs(in: segments)
        let participants = participants(for: segments, speech: speech)
        // Saved names go first, so that nobody else gets the same label.
        var labels: [String: String] = [:] // by participant
        var taken = Set<String>()
        for cluster in clusters {
            guard let name = savedNames[cluster] else { continue }
            taken.insert(name.lowercased())
            if let participant = participants[cluster] { labels[participant] = name }
        }
        var result: [String: String] = [:]
        for cluster in clusters where savedNames[cluster] == nil {
            guard let participant = participants[cluster], let name = participantNames[participant] else { continue }
            if labels[participant] == nil {
                var label = name
                var number = 2
                while !taken.insert(label.lowercased()).inserted {
                    label = "\(name) \(number)"
                    number += 1
                }
                labels[participant] = label
            }
            result[cluster] = labels[participant]
        }
        return result
    }

    /// The participant behind each voice. Only time counts in which the page was watched and
    /// this was the only voice in the audio.
    private static func participants(for segments: [DiarizedSegment], speech: [MeetSpeech]) -> [String: String] {
        func bins(_ start: Int64, _ end: Int64) -> Range<Int64> {
            let first = max(0, start) / binMs
            return first..<max(first, end / binMs)
        }
        var watched = Set<Int64>()
        var talking: [Int64: Set<String>] = [:]
        for entry in speech {
            if entry.id.isEmpty {
                watched.formUnion(bins(entry.start, entry.end))
            } else {
                for bin in bins(entry.start, entry.end) { talking[bin, default: []].insert(entry.id) }
            }
        }
        var voices: [Int64: Set<String>] = [:]
        for segment in segments {
            for bin in bins(segment.startMs, segment.endMs) where watched.contains(bin) {
                voices[bin, default: []].insert(segment.clusterID)
            }
        }

        var watchedBins: [String: Int] = [:]
        var shownBins: [String: Int] = [:]
        var alone: [String: [String: Int]] = [:]
        for (bin, clusters) in voices {
            guard clusters.count == 1, let cluster = clusters.first else { continue }
            watchedBins[cluster, default: 0] += 1
            guard let ids = talking[bin] else { continue }
            shownBins[cluster, default: 0] += 1
            if ids.count == 1, let id = ids.first { alone[cluster, default: [:]][id, default: 0] += 1 }
        }
        return alone.compactMapValues { counts in
            counts.max { ($0.value, $1.key) < ($1.value, $0.key) }
        }.filter { cluster, best in
            Int64(best.value) * binMs >= minimumAloneMs
                && Double(best.value) >= Double(shownBins[cluster] ?? 0) * minimumShareOfShownSpeech
                && Double(best.value) >= Double(watchedBins[cluster] ?? 0) * minimumShareOfWatchedTime
        }.mapValues(\.key)
    }

    /// A participant chooses their own Meet name, so it can't be one of OpenWispr's own labels.
    static func cleaned(_ name: String) -> String? {
        // Persian and Indic names and some emoji are written with these.
        let joiners = CharacterSet(charactersIn: "\u{200C}\u{200D}")
        let words = name
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.controlCharacters).subtracting(joiners))
            .filter { !$0.isEmpty }
        let trimmed = String(words.joined(separator: " ").prefix(80)).trimmingCharacters(in: .whitespaces)
        let visible = trimmed.components(separatedBy: joiners).joined()
        guard !visible.isEmpty else { return nil }
        let reserved = #"^(you|me|remote|(room )?speaker \d+)$"#
        guard visible.range(of: reserved, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        return trimmed
    }
}
