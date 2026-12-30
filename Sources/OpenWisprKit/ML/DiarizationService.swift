import Foundation
import FluidAudio
import os

// MARK: - Contracts

public struct DiarizedSegment: Equatable, Sendable {
    public let clusterID: String
    public let startMs: Int64
    public let endMs: Int64
    public let embedding: [Float]?

    public init(clusterID: String, startMs: Int64, endMs: Int64, embedding: [Float]? = nil) {
        self.clusterID = clusterID
        self.startMs = startMs
        self.endMs = endMs
        self.embedding = embedding
    }
}

public protocol DiarizationProviding: Sendable {
    func diarize(audioSamples: [Float]) async throws -> [DiarizedSegment]
}

public enum DiarizationError: Error, Equatable, LocalizedError, Sendable {
    case emptyAudio
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyAudio: return "There is no saved call audio to tell speakers apart."
        case let .failed(reason): return "Couldn’t tell the speakers apart: \(reason)"
        }
    }
}

// MARK: - FluidAudio PyAnnote + WeSpeaker (ANE)

/// Post-meeting `PyAnnote` segmentation + `WeSpeaker` embedding diarization via
/// FluidAudio CoreML on the ANE (`REQ-011`, `D-09`). Loads only from the pinned
/// `models/speaker-diarization-coreml` directory to stay offline.
public actor FluidAudioDiarizer: DiarizationProviding {
    private final class ManagerBox: @unchecked Sendable {
        let manager: DiarizerManager
        init(_ manager: DiarizerManager) { self.manager = manager }
    }

    public static let modelFolderName = "speaker-diarization-coreml"
    public static let defaultIdleTimeoutMs: Int64 = 15 * 60 * 1000

    private let modelsRoot: URL
    private let idleTimeoutMs: Int64
    private var managerBox: ManagerBox?
    private var lastUsedMs: Int64 = 0
    private var idleUnloadTask: Task<Void, Never>?
    private let logger = PrivacyLogger(category: .ml)

    public init(
        modelsRoot: URL = DatabaseManager.defaultDataDirectory().appendingPathComponent("models", isDirectory: true),
        idleTimeoutMs: Int64 = FluidAudioDiarizer.defaultIdleTimeoutMs
    ) {
        self.modelsRoot = modelsRoot
        self.idleTimeoutMs = idleTimeoutMs
    }

    public static func modelDirectory(modelsRoot: URL) -> URL {
        modelsRoot.appendingPathComponent(modelFolderName, isDirectory: true)
    }

    /// Verifies the `PyAnnote` segmentation and `WeSpeaker` embedding CoreML bundles exist.
    public static func modelsInstalled(modelsRoot: URL) -> Bool {
        let directory = modelDirectory(modelsRoot: modelsRoot)
        let required = [
            "pyannote_segmentation.mlmodelc/coremldata.bin",
            "wespeaker_v2.mlmodelc/coremldata.bin"
        ]
        return required.allSatisfy { relativePath in
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(relativePath).path)
        }
    }

    public func diarize(audioSamples: [Float]) async throws -> [DiarizedSegment] {
        guard !audioSamples.isEmpty else { throw DiarizationError.emptyAudio }
        let box = try await ensureLoaded()
        do {
            let result = try box.manager.performCompleteDiarization(audioSamples, sampleRate: 16_000)
            touch()
            return result.segments.map { segment in
                DiarizedSegment(
                    clusterID: segment.speakerId,
                    startMs: Int64((segment.startTimeSeconds * 1000.0).rounded()),
                    endMs: Int64((segment.endTimeSeconds * 1000.0).rounded()),
                    embedding: segment.embedding
                )
            }
        } catch {
            throw DiarizationError.failed(String(describing: error))
        }
    }

    private func touch() {
        lastUsedMs = EpochClock.nowMs()
        idleUnloadTask?.cancel()
        let timeout = idleTimeoutMs
        idleUnloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, timeout)) * 1_000_000)
            guard !Task.isCancelled else { return }
            await self?.unloadIfIdle()
        }
    }

    /// Unloads the CoreML diarization models after 15 minutes without use.
    public func unloadIfIdle() {
        guard managerBox != nil else { return }
        if EpochClock.nowMs() - lastUsedMs < idleTimeoutMs { return }
        unload()
        logger.log(.inference, detail: "diarizer unloaded after idle")
    }

    public func unload() {
        managerBox?.manager.cleanup()
        managerBox = nil
    }

    private func ensureLoaded() async throws -> ManagerBox {
        if let managerBox { return managerBox }
        guard Self.modelsInstalled(modelsRoot: modelsRoot) else {
            throw DictationEngineError.modelsNotInstalled("PyAnnote + WeSpeaker diarization")
        }
        let directory = Self.modelDirectory(modelsRoot: modelsRoot)
        logger.log(.inference, detail: "loading PyAnnote/WeSpeaker on ANE")
        do {
            let models = try await DiarizerModels.load(from: directory)
            let manager = DiarizerManager(config: .default)
            manager.initialize(models: models)
            let box = ManagerBox(manager)
            managerBox = box
            return box
        } catch {
            throw DiarizationError.failed(String(describing: error))
        }
    }
}

// MARK: - Cosine voiceprint matching

public struct VoiceprintMatch: Equatable, Sendable {
    public let voiceprintID: String
    public let displayName: String
    public let similarity: Double

    public init(voiceprintID: String, displayName: String, similarity: Double) {
        self.voiceprintID = voiceprintID
        self.displayName = displayName
        self.similarity = similarity
    }
}

/// L2-normalized cosine similarity voiceprint matcher (`threshold >= 0.72`, `REQ-011`).
public enum CosineVoiceprintMatcher {
    public static let matchThreshold: Double = 0.72

    public static func l2Normalized(_ vector: [Float]) -> [Float] {
        let sumSquares = vector.reduce(Float(0)) { $0 + $1 * $1 }
        let norm = sqrt(sumSquares)
        guard norm > 0, norm.isFinite else { return vector }
        return vector.map { $0 / norm }
    }

    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Double {
        guard !a.isEmpty, a.count == b.count else { return 0 }
        var dot: Double = 0
        var normA: Double = 0
        var normB: Double = 0
        for index in 0..<a.count {
            let x = Double(a[index])
            let y = Double(b[index])
            dot += x * y
            normA += x * x
            normB += y * y
        }
        guard normA > 0, normB > 0 else { return 0 }
        return dot / (sqrt(normA) * sqrt(normB))
    }

    /// Returns the best-matching voiceprint with cosine similarity `>= threshold`.
    public static func match(
        embedding: [Float],
        voiceprints: [Voiceprint],
        threshold: Double = CosineVoiceprintMatcher.matchThreshold
    ) -> VoiceprintMatch? {
        let query = l2Normalized(embedding)
        var best: VoiceprintMatch?
        for voiceprint in voiceprints {
            let similarity = cosineSimilarity(query, voiceprint.vector)
            guard similarity >= threshold else { continue }
            if best == nil || similarity > best!.similarity {
                best = VoiceprintMatch(
                    voiceprintID: voiceprint.id,
                    displayName: voiceprint.displayName,
                    similarity: similarity
                )
            }
        }
        return best
    }
}

// MARK: - Speaker identification & rename service

public struct SpeakerRenameOutcome: Equatable, Sendable {
    public let updatedTurns: Int
    public let voiceprintSaved: Bool
    public let voiceprintID: String?

    public init(updatedTurns: Int, voiceprintSaved: Bool, voiceprintID: String?) {
        self.updatedTurns = updatedTurns
        self.voiceprintSaved = voiceprintSaved
        self.voiceprintID = voiceprintID
    }
}

public struct SpeakerSuggestion: Equatable, Sendable {
    public enum Source: String, Sendable {
        case calendar
        case voiceprint
    }

    public let name: String
    public let source: Source
    public let voiceprintID: String?

    public init(name: String, source: Source, voiceprintID: String? = nil) {
        self.name = name
        self.source = source
        self.voiceprintID = voiceprintID
    }
}

/// In-memory cache of post-diarization cluster embeddings so an opt-in
/// "Remember voice locally" rename can save the embedding without re-running diarization.
public final class SpeakerEmbeddingCache: @unchecked Sendable {
    private let storage = OSAllocatedUnfairLock<[String: [Float]]>(initialState: [:])

    public init() {}

    private static func key(meetingID: String, speakerName: String) -> String {
        "\(meetingID)|\(speakerName.lowercased())"
    }

    public func store(meetingID: String, speakerName: String, embedding: [Float]) {
        storage.withLock { $0[Self.key(meetingID: meetingID, speakerName: speakerName)] = embedding }
    }

    public func embedding(meetingID: String, speakerName: String) -> [Float]? {
        storage.withLock { $0[Self.key(meetingID: meetingID, speakerName: speakerName)] }
    }

    public func store(meetingID: String, assignments: [SpeakerAssignment]) {
        for assignment in assignments {
            if let embedding = assignment.embedding {
                store(meetingID: meetingID, speakerName: assignment.speakerName, embedding: embedding)
            }
        }
    }
}

public struct SpeakerAssignment: Equatable, Sendable {
    public let clusterID: String
    public let speakerName: String
    public let voiceprintID: String?
    public let matchConfidence: Double?
    public let embedding: [Float]?
}

public enum SpeakerIdentificationService {
    // MARK: Cluster assignment

    /// Averages all WeSpeaker embeddings for a cluster and returns an L2-normalized vector.
    public static func clusterEmbedding(clusterID: String, segments: [DiarizedSegment]) -> [Float]? {
        var sum: [Float]?
        var count = 0
        for segment in segments where segment.clusterID == clusterID {
            guard let embedding = segment.embedding, !embedding.isEmpty else { continue }
            if sum == nil {
                sum = embedding
            } else if var current = sum, current.count == embedding.count {
                for index in 0..<current.count { current[index] += embedding[index] }
                sum = current
            }
            count += 1
        }
        guard let sum, count > 0 else { return nil }
        return CosineVoiceprintMatcher.l2Normalized(sum)
    }

    /// Ordered cluster IDs by first appearance (startMs).
    public static func orderedClusterIDs(in segments: [DiarizedSegment]) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for segment in segments.sorted(by: { $0.startMs < $1.startMs }) where !seen.contains(segment.clusterID) {
            seen.insert(segment.clusterID)
            ordered.append(segment.clusterID)
        }
        return ordered
    }

    private static func assignments(
        for clusters: [String],
        segments: [DiarizedSegment],
        voiceprints: [Voiceprint],
        threshold: Double,
        nameOffset: Int,
        namePrefix: String = "Speaker",
        meetNames: [String: String] = [:]
    ) -> [SpeakerAssignment] {
        clusters.enumerated().map { index, clusterID in
            let embedding = clusterEmbedding(clusterID: clusterID, segments: segments)
            if let embedding, let match = CosineVoiceprintMatcher.match(embedding: embedding, voiceprints: voiceprints, threshold: threshold) {
                return SpeakerAssignment(
                    clusterID: clusterID,
                    speakerName: match.displayName,
                    voiceprintID: match.voiceprintID,
                    matchConfidence: match.similarity,
                    embedding: embedding
                )
            }
            return SpeakerAssignment(
                clusterID: clusterID,
                speakerName: meetNames[clusterID] ?? "\(namePrefix) \(index + nameOffset)",
                voiceprintID: nil,
                matchConfidence: nil,
                embedding: embedding
            )
        }
    }

    /// Maps remote diarization clusters onto `remote` turns by time overlap.
    /// `You` and `pause` turns are never modified. A saved voice names a cluster first, then
    /// Google Meet's speaking times. Unmatched clusters are labeled
    /// `Speaker 2`, `Speaker 3`, ... (You is always #1).
    public static func assignRemoteTurns(
        meetingID: String,
        turns: [Turn],
        diarizedSegments: [DiarizedSegment],
        voiceprints: [Voiceprint],
        meetSpeech: [MeetSpeech] = [],
        threshold: Double = CosineVoiceprintMatcher.matchThreshold,
        firstSpeaker: Int = 2
    ) -> [Turn] {
        let clusters = orderedClusterIDs(in: diarizedSegments)
        func assign(_ meetNames: [String: String]) -> [SpeakerAssignment] {
            assignments(for: clusters, segments: diarizedSegments, voiceprints: voiceprints, threshold: threshold, nameOffset: firstSpeaker, meetNames: meetNames)
        }
        var map = assign([:])
        if !meetSpeech.isEmpty {
            let saved = Dictionary(uniqueKeysWithValues: map.filter { $0.voiceprintID != nil }.map { ($0.clusterID, $0.speakerName) })
            map = assign(MeetSpeakerNames.names(for: diarizedSegments, speech: meetSpeech, savedNames: saved))
        }
        let byCluster = Dictionary(uniqueKeysWithValues: map.map { ($0.clusterID, $0) })
        let sortedSegments = diarizedSegments.sorted { $0.startMs < $1.startMs }

        return turns.map { turn in
            guard turn.channelValue == .remote else { return turn }
            var updated = turn
            guard let segment = bestSegment(for: turn, in: sortedSegments), let assignment = byCluster[segment.clusterID] else {
                return updated
            }
            updated.clusterID = assignment.clusterID
            updated.speakerName = assignment.speakerName
            updated.voiceprintID = assignment.voiceprintID
            updated.matchConfidence = assignment.matchConfidence
            return updated
        }
    }

    /// Maps mic-channel diarization (`"Multiple speakers in room"`) onto `you` turns.
    /// The dominant cluster stays `You`; other clusters become `Speaker 2/3...`
    /// (or a matched voiceprint name).
    public static func assignRoomMicTurns(
        meetingID: String,
        turns: [Turn],
        diarizedSegments: [DiarizedSegment],
        voiceprints: [Voiceprint],
        threshold: Double = CosineVoiceprintMatcher.matchThreshold
    ) -> [Turn] {
        let clusters = orderedClusterIDs(in: diarizedSegments)
        guard !clusters.isEmpty else { return turns }

        // Dominant cluster = greatest total segment duration.
        var durations: [String: Int64] = [:]
        for segment in diarizedSegments {
            durations[segment.clusterID, default: 0] += max(0, segment.endMs - segment.startMs)
        }
        let dominant = clusters.max { lhs, rhs in
            (durations[lhs] ?? 0) < (durations[rhs] ?? 0)
        } ?? clusters[0]

        let others = clusters.filter { $0 != dominant }
        let otherAssignments = assignments(
            for: others,
            segments: diarizedSegments,
            voiceprints: voiceprints,
            threshold: threshold,
            nameOffset: 2,
            namePrefix: "Room Speaker"
        )
        let byCluster = Dictionary(uniqueKeysWithValues: otherAssignments.map { ($0.clusterID, $0) })
        let sortedSegments = diarizedSegments.sorted { $0.startMs < $1.startMs }

        return turns.map { turn in
            guard turn.channelValue == .you else { return turn }
            var updated = turn
            guard let segment = bestSegment(for: turn, in: sortedSegments) else { return updated }
            if segment.clusterID == dominant {
                updated.clusterID = segment.clusterID
                updated.speakerName = "You"
                updated.voiceprintID = nil
                updated.matchConfidence = nil
            } else if let assignment = byCluster[segment.clusterID] {
                updated.clusterID = segment.clusterID
                updated.speakerName = assignment.speakerName
                updated.voiceprintID = assignment.voiceprintID
                updated.matchConfidence = assignment.matchConfidence
            }
            return updated
        }
    }

    /// Best overlapping diarization segment; falls back to the nearest segment by midpoint.
    static func bestSegment(for turn: Turn, in sortedSegments: [DiarizedSegment]) -> DiarizedSegment? {
        guard !sortedSegments.isEmpty else { return nil }
        var bestOverlap: Int64 = 0
        var bestSegment: DiarizedSegment?
        for segment in sortedSegments {
            let overlap = min(turn.endMs, segment.endMs) - max(turn.startMs, segment.startMs)
            if overlap > bestOverlap {
                bestOverlap = overlap
                bestSegment = segment
            }
        }
        if let bestSegment, bestOverlap > 0 { return bestSegment }
        let midpoint = (turn.startMs + turn.endMs) / 2
        return sortedSegments.min { lhs, rhs in
            distance(midpoint, to: lhs) < distance(midpoint, to: rhs)
        }
    }

    private static func distance(_ point: Int64, to segment: DiarizedSegment) -> Int64 {
        if point < segment.startMs { return segment.startMs - point }
        if point > segment.endMs { return point - segment.endMs }
        return 0
    }

    // MARK: Rename / merge / voiceprints

    /// Saves or updates a WeSpeaker voiceprint, averaging embeddings weighted by `sample_count`.
    @discardableResult
    public static func saveOrUpdateVoiceprint(
        displayName: String,
        embedding: [Float],
        database: DatabaseManager,
        now: Int64 = EpochClock.nowMs()
    ) throws -> Voiceprint {
        let normalized = CosineVoiceprintMatcher.l2Normalized(embedding)
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = (try database.voiceprints()).first {
            $0.displayName.caseInsensitiveCompare(trimmedName) == .orderedSame
        }
        if var voiceprint = existing {
            let oldVector = voiceprint.vector
            let weighted: [Float]
            if oldVector.count == normalized.count, voiceprint.sampleCount > 0 {
                let count = Float(voiceprint.sampleCount)
                weighted = zip(oldVector, normalized).map { $0 * count + $1 }
            } else {
                weighted = normalized
            }
            voiceprint.embedding = Voiceprint.encode(vector: CosineVoiceprintMatcher.l2Normalized(weighted))
            voiceprint.sampleCount += 1
            voiceprint.updatedAt = now
            voiceprint.displayName = trimmedName
            try database.saveVoiceprint(voiceprint)
            return voiceprint
        }
        let voiceprint = Voiceprint(
            displayName: trimmedName,
            embedding: Voiceprint.encode(vector: normalized),
            sampleCount: 1,
            createdAt: now,
            updatedAt: now
        )
        try database.saveVoiceprint(voiceprint)
        return voiceprint
    }

    /// 1-click rename cascading within the current meeting only (D-07). Optionally
    /// opts in to saving/averaging the local voiceprint for future meetings.
    @discardableResult
    public static func renameSpeaker(
        meetingID: String,
        from oldName: String,
        to newName: String,
        rememberVoice: Bool,
        embedding: [Float]?,
        database: DatabaseManager,
        now: Int64 = EpochClock.nowMs()
    ) throws -> SpeakerRenameOutcome {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return SpeakerRenameOutcome(updatedTurns: 0, voiceprintSaved: false, voiceprintID: nil) }
        let updatedTurns = try database.renameSpeaker(meetingID: meetingID, from: oldName, to: trimmed)
        var voiceprintID: String?
        var saved = false
        if rememberVoice, let embedding, !embedding.isEmpty {
            let voiceprint = try saveOrUpdateVoiceprint(displayName: trimmed, embedding: embedding, database: database, now: now)
            voiceprintID = voiceprint.id
            saved = true
            try? database.setTurnsVoiceprint(meetingID: meetingID, speakerName: trimmed, voiceprintID: voiceprint.id, confidence: 1.0)
        }
        return SpeakerRenameOutcome(updatedTurns: updatedTurns, voiceprintSaved: saved, voiceprintID: voiceprintID)
    }

    /// Merges `source` into `target` within the current meeting only, optionally
    /// saving the merged voiceprint.
    @discardableResult
    public static func mergeSpeaker(
        meetingID: String,
        source: String,
        into target: String,
        rememberVoice: Bool,
        embedding: [Float]?,
        database: DatabaseManager,
        now: Int64 = EpochClock.nowMs()
    ) throws -> SpeakerRenameOutcome {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, source != trimmed else {
            return SpeakerRenameOutcome(updatedTurns: 0, voiceprintSaved: false, voiceprintID: nil)
        }
        let updatedTurns = try database.mergeSpeakers(meetingID: meetingID, source: source, into: trimmed)
        var voiceprintID: String?
        var saved = false
        if rememberVoice, let embedding, !embedding.isEmpty {
            let voiceprint = try saveOrUpdateVoiceprint(displayName: trimmed, embedding: embedding, database: database, now: now)
            voiceprintID = voiceprint.id
            saved = true
            try? database.setTurnsVoiceprint(meetingID: meetingID, speakerName: trimmed, voiceprintID: voiceprint.id, confidence: 1.0)
        }
        return SpeakerRenameOutcome(updatedTurns: updatedTurns, voiceprintSaved: saved, voiceprintID: voiceprintID)
    }

    // MARK: Identify Speaker modal data

    /// Calendar attendee suggestions (excluding the current user and speakers already
    /// named in this meeting) followed by saved local voiceprints.
    public static func suggestions(
        currentSpeaker: String,
        calendarAttendees: [String],
        savedVoiceprints: [Voiceprint],
        remoteSpeakersInMeeting: [String]
    ) -> [SpeakerSuggestion] {
        let blocked = Set(
            (["you", "me", currentSpeaker] + remoteSpeakersInMeeting)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        var seen = Set<String>()
        var results: [SpeakerSuggestion] = []
        for attendee in calendarAttendees {
            let name = attendee.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let key = name.lowercased()
            guard !blocked.contains(key), seen.insert(key).inserted else { continue }
            results.append(SpeakerSuggestion(name: name, source: .calendar))
        }
        for voiceprint in savedVoiceprints {
            let name = voiceprint.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let key = name.lowercased()
            guard !blocked.contains(key), seen.insert(key).inserted else { continue }
            results.append(SpeakerSuggestion(name: name, source: .voiceprint, voiceprintID: voiceprint.id))
        }
        return results
    }

    /// Dynamic "Merge with…" menu: every other remote speaker in the current meeting.
    public static func mergeCandidates(currentSpeaker: String, remoteSpeakersInMeeting: [String]) -> [String] {
        var seen = Set<String>()
        return remoteSpeakersInMeeting.filter { name in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != currentSpeaker else { return false }
            return seen.insert(trimmed.lowercased()).inserted
        }
    }
}

// MARK: - Identify Speaker draft state

/// Pure draft state for the Identify Speaker modal. `rememberVoice` is always
/// unchecked by default (biometric consent, D-07 / REQ-011).
public struct IdentifySpeakerDraft: Equatable, Sendable {
    public var currentSpeaker: String
    public var name: String
    public var mergeInto: String?
    public var rememberVoice: Bool = false

    public init(currentSpeaker: String) {
        self.currentSpeaker = currentSpeaker
        self.name = ""
    }

    public var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var canApply: Bool {
        if let mergeInto, !mergeInto.isEmpty { return true }
        return !trimmedName.isEmpty
    }

    /// Final label to apply: the merge target when merging, otherwise the typed name.
    public var resolvedTargetName: String? {
        if let mergeInto, !mergeInto.isEmpty { return mergeInto }
        return trimmedName.isEmpty ? nil : trimmedName
    }

    public var isMerge: Bool {
        if let mergeInto, !mergeInto.isEmpty { return true }
        return false
    }
}

// MARK: - Post-meeting diarization orchestration

/// Runs post-meeting diarization on retained CAF audio and persists the identified
/// turns into SQLite (REQ-011). Also handles optional room-mic diarization.
public final class PostMeetingDiarizer: @unchecked Sendable {
    public let database: DatabaseManager
    public let diarizer: (any DiarizationProviding)?
    public let transcriber: (any DictationTranscribing)?
    public let embeddingCache: SpeakerEmbeddingCache
    private let logger = PrivacyLogger(category: .meeting)

    public init(
        database: DatabaseManager,
        diarizer: (any DiarizationProviding)?,
        transcriber: (any DictationTranscribing)? = nil,
        embeddingCache: SpeakerEmbeddingCache = SpeakerEmbeddingCache()
    ) {
        self.database = database
        self.diarizer = diarizer
        self.transcriber = transcriber
        self.embeddingCache = embeddingCache
    }

    /// Transcribes the saved `You` + `Remote` audio and (when available) diarizes
    /// the remote channel, matches voiceprints (>= 0.72), and atomically replaces the
    /// meeting's turns with real transcript text + speaker labels.
    ///
    /// With `transcriber == nil` this behaves as speaker-only diarization and keeps
    /// any existing turn text intact. Returns `true` when turns changed.
    @discardableResult
    public func processMeeting(meetingID: String, remoteSamples: [Float], youSamples: [Float] = [], meetSpeech: [MeetSpeech] = []) async -> Bool {
        guard let meeting = try? database.meeting(id: meetingID) else { return false }
        var existingTurns = (try? database.turns(meetingID: meetingID)) ?? []
        var remoteSamples = remoteSamples
        var youSamples = youSamples
        // A pendant records the whole room on one channel. Nobody in it is known to be the
        // user, so it is split by speaker the way the far side of a call is.
        let isRoom = meeting.platformValue == .omi
        if isRoom, !youSamples.isEmpty {
            (remoteSamples, youSamples) = (youSamples, [])
            existingTurns = existingTurns.map { turn in
                guard turn.channelValue == .you else { return turn }
                var room = turn
                room.channel = TurnChannel.remote.rawValue
                room.speakerName = "Speaker 1"
                return room
            }
        }
        let firstSpeaker = isRoom ? 1 : 2
        let voiceprints = (try? database.voiceprints()) ?? []
        var changed = false

        func durationMs(_ samples: [Float]) -> Int64 {
            Int64((Double(samples.count) / CAFWriter.sampleRate * 1000.0).rounded())
        }
        func slice(_ samples: [Float], startMs: Int64, endMs: Int64) -> [Float] {
            let start = max(0, min(samples.count, Int(Double(max(0, startMs)) * CAFWriter.sampleRate / 1000.0)))
            let end = max(start, min(samples.count, Int(Double(max(startMs + 1, endMs)) * CAFWriter.sampleRate / 1000.0)))
            return Array(samples[start..<end])
        }

        let existingYou = existingTurns.filter { $0.channelValue == .you }
        let existingRemote = existingTurns.filter { $0.channelValue == .remote }
        let pauseTurns = existingTurns.filter { $0.channelValue == .pause }
        var newTurns: [Turn] = []

        // 1. Transcribe the You (microphone) channel per existing timestamp window so
        // You speech stays interleaved with remote diarized turns chronologically.
        if let transcriber, !youSamples.isEmpty {
            if existingYou.isEmpty {
                let text = ((try? await transcriber.transcribe(samples: youSamples)) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    newTurns.append(Turn(
                        id: "\(meetingID)-you-0",
                        meetingID: meetingID,
                        channel: .you,
                        speakerName: "You",
                        startMs: 0,
                        endMs: max(1, durationMs(youSamples)),
                        text: text
                    ))
                    changed = true
                }
            } else {
                var anyText = false
                for existing in existingYou {
                    let sliceSamples = slice(youSamples, startMs: existing.startMs, endMs: existing.endMs)
                    var updated = existing
                    if !sliceSamples.isEmpty,
                       let rawText = try? await transcriber.transcribe(samples: sliceSamples) {
                        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty {
                            updated.text = text
                            anyText = true
                        }
                    }
                    newTurns.append(updated)
                }
                if anyText { changed = true }
            }
        } else {
            newTurns.append(contentsOf: existingYou)
        }

        // 2. Diarize and/or transcribe the Remote (Process Tap) channel.
        var handledRemote = false
        if let diarizer, !remoteSamples.isEmpty {
            if let segments = try? await diarizer.diarize(audioSamples: remoteSamples), !segments.isEmpty {
                let orderedSegments = segments.sorted { $0.startMs < $1.startMs }
                if let transcriber {
                    var remoteTurns: [Turn] = []
                    var anyText = false
                    for (index, segment) in orderedSegments.enumerated() {
                        let sliceSamples = slice(remoteSamples, startMs: segment.startMs, endMs: segment.endMs)
                        var text = ""
                        if !sliceSamples.isEmpty {
                            text = ((try? await transcriber.transcribe(samples: sliceSamples)) ?? "")
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                        if !text.isEmpty { anyText = true }
                        remoteTurns.append(Turn(
                            id: "\(meetingID)-seg-\(index)-\(segment.clusterID)",
                            meetingID: meetingID,
                            channel: .remote,
                            clusterID: segment.clusterID,
                            speakerName: "Remote",
                            startMs: segment.startMs,
                            endMs: max(segment.startMs + 1, segment.endMs),
                            text: text
                        ))
                    }
                    if anyText {
                        newTurns.append(contentsOf: SpeakerIdentificationService.assignRemoteTurns(
                            meetingID: meetingID,
                            turns: remoteTurns,
                            diarizedSegments: segments,
                            voiceprints: voiceprints,
                            meetSpeech: meetSpeech,
                            firstSpeaker: firstSpeaker
                        ))
                        // Where the audio is damaged there is only silence, and the draft is all there is.
                        newTurns.append(contentsOf: existingRemote.filter { draft in
                            !draft.text.isEmpty
                                && !remoteTurns.contains { $0.startMs < draft.endMs && $0.endMs > draft.startMs }
                                && slice(remoteSamples, startMs: draft.startMs, endMs: draft.endMs).allSatisfy { $0 == 0 }
                        }.map { draft in
                            var kept = draft
                            if kept.speakerName == "Remote" { kept.speakerName = "Speaker \(firstSpeaker)" }
                            return kept
                        })
                        changed = true
                        handledRemote = true
                    }
                } else {
                    let assigned = SpeakerIdentificationService.assignRemoteTurns(
                        meetingID: meetingID,
                        turns: existingTurns,
                        diarizedSegments: segments,
                        voiceprints: voiceprints,
                        meetSpeech: meetSpeech,
                        firstSpeaker: firstSpeaker
                    ).filter { $0.channelValue == .remote }
                    newTurns.append(contentsOf: assigned)
                    changed = true
                    handledRemote = true
                }

                if handledRemote {
                    let clusters = SpeakerIdentificationService.orderedClusterIDs(in: segments)
                    let allRemote = newTurns.filter { $0.channelValue == .remote }
                    let assignments = clusters.enumerated().map { index, clusterID -> SpeakerAssignment in
                        let turn = allRemote.first { $0.clusterID == clusterID }
                        return SpeakerAssignment(
                            clusterID: clusterID,
                            speakerName: turn?.speakerName ?? "Speaker \(index + firstSpeaker)",
                            voiceprintID: turn?.voiceprintID,
                            matchConfidence: turn?.matchConfidence,
                            embedding: SpeakerIdentificationService.clusterEmbedding(clusterID: clusterID, segments: segments)
                        )
                    }
                    embeddingCache.store(meetingID: meetingID, assignments: assignments)
                }
            }
        }

        if !handledRemote {
            // No diarization applied: transcribe each existing remote window so its
            // timestamps and speaker labels survive, or the whole channel as one turn.
            if let transcriber, !remoteSamples.isEmpty {
                if existingRemote.isEmpty {
                    let text = ((try? await transcriber.transcribe(samples: remoteSamples)) ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        newTurns.append(Turn(
                            id: "\(meetingID)-remote-0",
                            meetingID: meetingID,
                            channel: .remote,
                            speakerName: "Speaker \(firstSpeaker)",
                            startMs: 0,
                            endMs: max(1, durationMs(remoteSamples)),
                            text: text
                        ))
                        changed = true
                    }
                } else {
                    var anyText = false
                    for existing in existingRemote {
                        let sliceSamples = slice(remoteSamples, startMs: existing.startMs, endMs: existing.endMs)
                        var updated = existing
                        if !sliceSamples.isEmpty,
                           let rawText = try? await transcriber.transcribe(samples: sliceSamples) {
                            let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !text.isEmpty {
                                updated.text = text
                                anyText = true
                            }
                        }
                        if updated.speakerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || updated.speakerName == "Remote" {
                            updated.speakerName = "Speaker \(firstSpeaker)"
                        }
                        newTurns.append(updated)
                    }
                    if anyText { changed = true }
                }
            } else {
                newTurns.append(contentsOf: existingRemote)
            }
        }

        // 3. Preserve `[Dictation pause — Xs]` markers and persist atomically.
        newTurns.append(contentsOf: pauseTurns)
        newTurns.sort { lhs, rhs in
            if lhs.startMs != rhs.startMs { return lhs.startMs < rhs.startMs }
            return lhs.id < rhs.id
        }
        guard changed || newTurns.count != existingTurns.count else { return false }
        do {
            try database.replaceTurns(meetingID: meetingID, with: newTurns)
            logger.log(.inference, detail: "meeting transcript updated turns=\(newTurns.count)")
            return true
        } catch {
            return false
        }
    }

    /// Re-runs diarization on the `You` (mic) audio when `"Multiple speakers in room"`
    /// is enabled, preserving remote turns.
    @discardableResult
    public func applyRoomDiarization(meetingID: String, micSamples: [Float]) async -> Bool {
        guard let diarizer, !micSamples.isEmpty else { return false }
        // `processMeeting` has already split a pendant recording, with nobody assumed to be "You".
        guard (try? database.meeting(id: meetingID))?.platformValue != .omi else { return false }
        let segments: [DiarizedSegment]
        do {
            segments = try await diarizer.diarize(audioSamples: micSamples)
        } catch {
            return false
        }
        guard !segments.isEmpty else { return false }
        let turns = (try? database.turns(meetingID: meetingID)) ?? []
        let voiceprints = (try? database.voiceprints()) ?? []
        let updated = SpeakerIdentificationService.assignRoomMicTurns(
            meetingID: meetingID,
            turns: turns,
            diarizedSegments: segments,
            voiceprints: voiceprints
        )
        // Cache mic-cluster embeddings for opt-in voiceprint saving.
        let clusters = SpeakerIdentificationService.orderedClusterIDs(in: segments)
        let assignments = clusters.compactMap { clusterID -> SpeakerAssignment? in
            guard let embedding = SpeakerIdentificationService.clusterEmbedding(clusterID: clusterID, segments: segments) else { return nil }
            let speakerName = updated.first { $0.clusterID == clusterID }?.speakerName ?? "You"
            return SpeakerAssignment(clusterID: clusterID, speakerName: speakerName, voiceprintID: nil, matchConfidence: nil, embedding: embedding)
        }
        embeddingCache.store(meetingID: meetingID, assignments: assignments)
        do {
            try database.replaceTurns(meetingID: meetingID, with: updated)
            return true
        } catch {
            return false
        }
    }

    public func cachedEmbedding(meetingID: String, speakerName: String) -> [Float]? {
        embeddingCache.embedding(meetingID: meetingID, speakerName: speakerName)
    }
}

extension DatabaseManager {
    /// Links all turns with `speaker_name` in a meeting to a saved voiceprint.
    public func setTurnsVoiceprint(meetingID: String, speakerName: String, voiceprintID: String, confidence: Double?) throws {
        try changeTurns(meetingID: meetingID) { db in
            if let confidence {
                try db.execute(
                    sql: """
                    UPDATE turns SET voiceprint_id = ?, match_confidence = ?
                    WHERE meeting_id = ? AND speaker_name = ?
                    """,
                    arguments: [voiceprintID, confidence, meetingID, speakerName]
                )
            } else {
                try db.execute(
                    sql: """
                    UPDATE turns SET voiceprint_id = ?
                    WHERE meeting_id = ? AND speaker_name = ?
                    """,
                    arguments: [voiceprintID, meetingID, speakerName]
                )
            }
        }
    }
}
