import Foundation
import OpenWisprKit

/// What is already done for one meeting. Kept beside its audio, so work goes on after the app was closed.
struct MeetingProgress: Codable {
    struct Stretch: Codable, Equatable {
        var startMs: Int64
        var endMs: Int64
        var speaker: String
        var voiceprintID: String?
        var confidence: Double?
    }
    static let maxFailures = 3
    var stretches: [Stretch]?
    /// How each speaker sounds, for remembering a voice when it gets a name.
    var voices: [String: [Float]] = [:]
    var done = 0
    var failures = 0
    var isDamaged = false

    var fraction: Double { stretches.map { $0.isEmpty ? 1 : 0.25 + 0.7 * Double(done) / Double($0.count) } ?? 0.05 }
    var hasFailed: Bool { failures >= Self.maxFailures }

    static func folder(_ meetingID: String) -> URL { DatabaseManager.defaultDataDirectory().appending(path: "audio/\(meetingID)", directoryHint: .isDirectory) }
    static func load(_ meetingID: String) -> MeetingProgress {
        (try? JSONDecoder().decode(Self.self, from: Data(contentsOf: folder(meetingID).appending(path: "progress.json")))) ?? MeetingProgress()
    }
    func save(_ meetingID: String) {
        try? FileManager.default.createDirectory(at: Self.folder(meetingID), withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: Self.folder(meetingID).appending(path: "progress.json"), options: .atomic)
    }
}

/// Turns a finished recording into who said what. Speakers are found first, over the whole meeting.
actor MeetingProcessor {
    private let database: DatabaseManager
    private let transcriber: any DictationTranscribing
    private let diarizer: any DiarizationProviding
    private let changed: @Sendable (String, MeetingProgress) -> Void

    static let longestStretchMs: Int64 = 30_000
    static let partMs: Int64 = 5 * 60_000

    init(
        database: DatabaseManager, transcriber: any DictationTranscribing, diarizer: any DiarizationProviding,
        changed: @escaping @Sendable (String, MeetingProgress) -> Void
    ) {
        (self.database, self.transcriber, self.diarizer, self.changed) = (database, transcriber, diarizer, changed)
    }

    /// Runs until the transcript is complete, or it failed three times. Returns true when complete.
    func process(_ id: String) async -> Bool {
        var progress = MeetingProgress.load(id)
        while !progress.hasFailed, !Task.isCancelled {
            // Counted before the work, so a meeting that makes the app stop is not tried for ever.
            progress.failures += 1
            progress.save(id)
            do {
                try await attempt(id, &progress)
                return true
            } catch is CancellationError {
                break
            } catch {
                if progress.isDamaged { progress.failures = MeetingProgress.maxFailures }
                progress.save(id)
            }
        }
        changed(id, progress)
        return false
    }

    private func attempt(_ id: String, _ progress: inout MeetingProgress) async throws {
        changed(id, progress)
        let files = AudioChunkStore.chunkFiles(in: MeetingProgress.folder(id), channel: .remote)
        // One damaged file leaves silence in its place, not a lost meeting.
        var samples: [Float] = []
        for file in files { samples += (try? CAFWriter.readSamples(from: file)) ?? [] }
        guard samples.count >= Int(CAFWriter.sampleRate) / 2 else {
            progress.isDamaged = true
            throw DictationEngineError.emptyAudio
        }

        if progress.stretches == nil {
            let segments = try await diarizer.diarize(audioSamples: samples)
            let voiceprints = (try? database.voiceprints()) ?? []
            (progress.stretches, progress.voices) = Self.plan(segments, samples: samples, voiceprints: voiceprints)
            progress.done = 0
            progress.failures = 1
            progress.save(id)
            changed(id, progress)
        }
        let stretches = progress.stretches ?? []
        let terms = (try? database.activeDictionaryEntries()) ?? []
        let existing = try database.turns(meetingID: id)
        let pauses = existing.filter { $0.channelValue == .pause }
        var turns = existing.filter { $0.channelValue == .remote && $0.id.hasPrefix("\(id)-part-") && !$0.text.isEmpty }

        while progress.done < stretches.count {
            try Task.checkCancellation()
            var length: Int64 = 0
            var next = progress.done
            while next < stretches.count, length < Self.partMs {
                let stretch = stretches[next]
                length += stretch.endMs - stretch.startMs
                let text = try await transcriber.transcribe(samples: Self.slice(samples, stretch.startMs, stretch.endMs))
                if !text.isEmpty {
                    turns.removeAll { $0.id == Self.turnID(id, next) }
                    turns.append(Turn(
                        id: Self.turnID(id, next), meetingID: id, channel: .remote, clusterID: stretch.speaker, speakerName: stretch.speaker,
                        voiceprintID: stretch.voiceprintID, matchConfidence: stretch.confidence, startMs: stretch.startMs, endMs: stretch.endMs,
                        text: PersonalDictionaryEngine.apply(to: text, entries: terms)
                    ))
                }
                next += 1
                var now = progress
                now.done = next
                changed(id, now)
            }
            // Text first, then the note that it is done. The other way round could lose a part.
            try database.replaceTurns(meetingID: id, with: (turns + pauses).sorted { ($0.startMs, $0.id) < ($1.startMs, $1.id) })
            progress.done = next
            progress.failures = 1
            progress.save(id)
        }
        if turns.isEmpty { try database.replaceTurns(meetingID: id, with: pauses) }
        progress.failures = 0
        progress.save(id)
    }

    private static func turnID(_ id: String, _ index: Int) -> String { "\(id)-part-\(String(format: "%05d", index))" }

    private static func slice(_ samples: [Float], _ start: Int64, _ end: Int64) -> [Float] {
        let from = min(samples.count, max(0, Int(start) * 16)), to = min(samples.count, max(from, Int(end) * 16))
        return Array(samples[from..<to])
    }

    /// Names the speakers and cuts the meeting into stretches of one speaker, at most 30 seconds long.
    static func plan(_ found: [DiarizedSegment], samples: [Float], voiceprints: [Voiceprint]) -> ([MeetingProgress.Stretch], [String: [Float]]) {
        let end = Int64(samples.count / 16)
        var segments = found.filter { $0.endMs > $0.startMs && $0.startMs < end }.sorted { $0.startMs < $1.startMs }
        if segments.isEmpty { segments = [DiarizedSegment(clusterID: "all", startMs: 0, endMs: end)] }

        var names: [String: MeetingProgress.Stretch] = [:]
        var voices: [String: [Float]] = [:]
        for (index, cluster) in SpeakerIdentificationService.orderedClusterIDs(in: segments).enumerated() {
            let voice = SpeakerIdentificationService.clusterEmbedding(clusterID: cluster, segments: segments)
            let match = voice.flatMap { CosineVoiceprintMatcher.match(embedding: $0, voiceprints: voiceprints) }
            let name = match?.displayName ?? "Speaker \(index + 1)"
            names[cluster] = .init(startMs: 0, endMs: 0, speaker: name, voiceprintID: match?.voiceprintID, confidence: match?.similarity)
            if voices[name] == nil { voices[name] = voice }
        }

        var stretches: [MeetingProgress.Stretch] = []
        for segment in segments {
            var stretch = names[segment.clusterID]!
            (stretch.startMs, stretch.endMs) = (segment.startMs, min(end, segment.endMs))
            if let last = stretches.last, last.speaker == stretch.speaker, stretch.startMs - last.endMs < 1500 {
                stretches[stretches.count - 1].endMs = max(last.endMs, stretch.endMs)
            } else {
                stretches.append(stretch)
            }
        }
        return (stretches.flatMap { cut($0, samples) }, voices)
    }

    /// Splits at the quietest moment between 15 and 30 seconds, so no word is cut in half.
    private static func cut(_ stretch: MeetingProgress.Stretch, _ samples: [Float]) -> [MeetingProgress.Stretch] {
        var rest = stretch, pieces: [MeetingProgress.Stretch] = []
        while rest.endMs - rest.startMs > longestStretchMs {
            let moments = stride(from: rest.startMs + longestStretchMs / 2, to: rest.startMs + longestStretchMs, by: 100)
            let quietest = moments.min { loudness(samples, $0) < loudness(samples, $1) }!
            var piece = rest
            piece.endMs = quietest + 100
            rest.startMs = piece.endMs
            pieces.append(piece)
        }
        return pieces + [rest]
    }

    private static func loudness(_ samples: [Float], _ ms: Int64) -> Float { slice(samples, ms, ms + 200).reduce(0) { $0 + $1 * $1 } }
}
