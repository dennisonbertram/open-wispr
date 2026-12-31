import Foundation
import GRDB

// MARK: - Enumerations

/// Supported meeting platforms (architecture.md §3: `meetings.platform`).
public enum MeetingPlatform: String, Codable, CaseIterable, Sendable {
    case googleMeet = "Google Meet"
    case zoom = "Zoom"
    case slackHuddle = "Slack Huddle"
    /// Also calls from Messages, and iPhone calls answered on the Mac.
    case faceTime = "FaceTime"
    case whatsApp = "WhatsApp"
    case telegram = "Telegram"
    case manual = "Manual"
    /// Recorded in the room with the Omi pendant.
    case omi = "Omi"

    /// Apps for calls between people. They also use the microphone for voice messages.
    public static let personal: Set<MeetingPlatform> = [.faceTime, .whatsApp, .telegram]
    /// These are never a Google Meet call. A recording started by hand may be one.
    public static let notMeet = personal.union([.zoom, .slackHuddle])
}

public enum MeetingStatus: String, Codable, Sendable {
    case recording
    case finalizing
    case completed
    case interrupted
}

/// Architecture.md §3: `turns.channel` (`you` | `remote` | `pause`).
public enum TurnChannel: String, Codable, Sendable {
    case you
    case remote
    case pause
}

/// Summary source persisted in `meetings.summary_source` (REQ-012).
public enum SummarySource: String, Codable, Sendable {
    case localQwen = "Local Qwen3-4B"
    case byoAnthropic = "BYO Anthropic"
    case byoOpenAICompatible = "BYO OpenAI-Compatible"
    case byoOllama = "BYO Ollama"
    /// Some map-reduce chunks used BYO while others fell back to local Qwen3-4B.
    case mixedBYOAndLocal = "BYO + Local Qwen3-4B"

    #if os(macOS)
    private static let device = "Mac"
    #else
    private static let device = "iPhone"
    #endif

    /// On-screen credit. The raw values are stored in the database and in exports, so they stay as they are.
    public static func credit(for stored: String?) -> String {
        guard let stored else { return "Written on this \(device)" }
        switch SummarySource(rawValue: stored) {
        case .localQwen: return "Written on this \(device)"
        case .byoAnthropic: return "Written by Anthropic"
        case .byoOpenAICompatible: return "Written by your AI provider"
        case .byoOllama: return "Written by Ollama"
        case .mixedBYOAndLocal: return "Written by your AI provider and this \(device)"
        case nil: return "Written by \(stored)"
        }
    }
}

public struct MeetingSummary: Codable, Equatable, Sendable {
    public var topics: [String]
    public var decisions: [String]
    public var actions: [String]

    public init(topics: [String] = [], decisions: [String] = [], actions: [String] = []) {
        self.topics = topics
        self.decisions = decisions
        self.actions = actions
    }

    /// Flattened plain text used for the `meetings.summary_text` FTS5 column.
    public var flattenedText: String {
        let sections: [(String, [String])] = [
            ("Key Topics", topics),
            ("Decisions", decisions),
            ("Action Items", actions)
        ]
        return sections
            .filter { !$0.1.isEmpty }
            .map { title, items in
                "\(title)\n" + items.map { "- \($0)" }.joined(separator: "\n")
            }
            .joined(separator: "\n\n")
    }

    public var isEmpty: Bool {
        topics.isEmpty && decisions.isEmpty && actions.isEmpty
    }
}

// MARK: - Records

/// SQLite row for `meetings`. All timestamps are Unix epoch milliseconds (`Int64`).
public struct Meeting: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Equatable, Sendable {
    public static let databaseTableName = "meetings"

    public var id: String
    public var title: String
    public var platform: String
    public var calendarEventID: String?
    public var attendeesJSON: String?
    public var startedAt: Int64
    public var endedAt: Int64?
    public var status: String
    public var roomDiarize: Bool
    public var summaryJSON: String?
    public var summaryText: String?
    public var summarySource: String?
    public var audioDir: String?
    public var audioDeletedAt: Int64?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case platform
        case calendarEventID = "calendar_event_id"
        case attendeesJSON = "attendees_json"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case status
        case roomDiarize = "room_diarize"
        case summaryJSON = "summary_json"
        case summaryText = "summary_text"
        case summarySource = "summary_source"
        case audioDir = "audio_dir"
        case audioDeletedAt = "audio_deleted_at"
    }

    public init(
        id: String = UUID().uuidString,
        title: String,
        platform: MeetingPlatform,
        calendarEventID: String? = nil,
        attendeesJSON: String? = nil,
        startedAt: Int64,
        endedAt: Int64? = nil,
        status: MeetingStatus = .recording,
        roomDiarize: Bool = false,
        summaryJSON: String? = nil,
        summaryText: String? = nil,
        summarySource: String? = nil,
        audioDir: String? = nil,
        audioDeletedAt: Int64? = nil
    ) {
        self.id = id
        self.title = title
        self.platform = platform.rawValue
        self.calendarEventID = calendarEventID
        self.attendeesJSON = attendeesJSON
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.status = status.rawValue
        self.roomDiarize = roomDiarize
        self.summaryJSON = summaryJSON
        self.summaryText = summaryText
        self.summarySource = summarySource
        self.audioDir = audioDir
        self.audioDeletedAt = audioDeletedAt
    }

    /// Where this meeting's recordings are. The stored path is absolute, so it goes stale when the home
    /// folder is renamed or moved; a folder with the meeting's name under `audioRoot` comes first.
    public func audioDirectory(in audioRoot: URL) -> URL? {
        // The id must name one folder directly inside `audioRoot`.
        let own = ["", ".", ".."].contains(id) || id.contains("/") ? nil : audioRoot.appendingPathComponent(id, isDirectory: true)
        if let own, FileManager.default.fileExists(atPath: own.path) { return own }
        if let audioDir, !audioDir.isEmpty { return URL(fileURLWithPath: audioDir, isDirectory: true) }
        return own
    }

    public var platformValue: MeetingPlatform {
        MeetingPlatform(rawValue: platform) ?? .manual
    }

    public var statusValue: MeetingStatus {
        MeetingStatus(rawValue: status) ?? .completed
    }

    public var durationMs: Int64? {
        guard let endedAt else { return nil }
        return max(0, endedAt - startedAt)
    }
}

/// SQLite row for `turns`.
public struct Turn: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Equatable, Sendable {
    public static let databaseTableName = "turns"

    public var id: String
    public var meetingID: String
    public var channel: String
    public var clusterID: String?
    public var speakerName: String
    public var voiceprintID: String?
    public var matchConfidence: Double?
    public var startMs: Int64
    public var endMs: Int64
    public var text: String

    enum CodingKeys: String, CodingKey {
        case id
        case meetingID = "meeting_id"
        case channel
        case clusterID = "cluster_id"
        case speakerName = "speaker_name"
        case voiceprintID = "voiceprint_id"
        case matchConfidence = "match_confidence"
        case startMs = "start_ms"
        case endMs = "end_ms"
        case text
    }

    public init(
        id: String = UUID().uuidString,
        meetingID: String,
        channel: TurnChannel,
        clusterID: String? = nil,
        speakerName: String,
        voiceprintID: String? = nil,
        matchConfidence: Double? = nil,
        startMs: Int64,
        endMs: Int64,
        text: String
    ) {
        self.id = id
        self.meetingID = meetingID
        self.channel = channel.rawValue
        self.clusterID = clusterID
        self.speakerName = speakerName
        self.voiceprintID = voiceprintID
        self.matchConfidence = matchConfidence
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
    }

    public var channelValue: TurnChannel {
        TurnChannel(rawValue: channel) ?? .remote
    }
}

/// SQLite row for `voiceprints`. `embedding` holds an L2-normalized Float32 vector blob.
public struct Voiceprint: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Equatable, Sendable {
    public static let databaseTableName = "voiceprints"

    public var id: String
    public var displayName: String
    public var embedding: Data
    public var sampleCount: Int
    public var createdAt: Int64
    public var updatedAt: Int64

    enum CodingKeys: String, CodingKey {
        case id
        case displayName = "display_name"
        case embedding
        case sampleCount = "sample_count"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        id: String = UUID().uuidString,
        displayName: String,
        embedding: Data,
        sampleCount: Int = 1,
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.displayName = displayName
        self.embedding = embedding
        self.sampleCount = sampleCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Decodes the stored little-endian Float32 vector.
    public var vector: [Float] {
        embedding.withUnsafeBytes { raw in
            let count = raw.count / MemoryLayout<Float>.size
            guard count > 0 else { return [] }
            let bound = raw.bindMemory(to: Float.self)
            return Array(bound.prefix(count))
        }
    }

    public static func encode(vector: [Float]) -> Data {
        vector.withUnsafeBufferPointer { buffer in
            Data(buffer: buffer)
        }
    }
}

/// SQLite row for `dictionary_entries` (REQ-015).
public struct DictionaryEntry: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Equatable, Sendable {
    public static let databaseTableName = "dictionary_entries"

    public var id: String
    public var misspelling: String
    public var replacement: String
    public var updatedAt: Int64

    enum CodingKeys: String, CodingKey {
        case id
        case misspelling
        case replacement
        case updatedAt = "updated_at"
    }

    public init(
        id: String = UUID().uuidString,
        misspelling: String = "",
        replacement: String,
        updatedAt: Int64
    ) {
        self.id = id
        self.misspelling = misspelling
        self.replacement = replacement
        self.updatedAt = updatedAt
    }
}

/// SQLite row for `ignored_apps` (persists `"Ignore App"` dismissals from VIEW-02).
public struct IgnoredApp: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Equatable, Sendable {
    public static let databaseTableName = "ignored_apps"

    public var bundleID: String
    public var createdAt: Int64

    public var id: String { bundleID }

    enum CodingKeys: String, CodingKey {
        case bundleID = "bundle_id"
        case createdAt = "created_at"
    }

    public init(bundleID: String, createdAt: Int64) {
        self.bundleID = bundleID
        self.createdAt = createdAt
    }
}

/// SQLite row for `dictations`: the final text of one push-to-talk utterance.
public struct Dictation: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable, Sendable {
    public static let databaseTableName = "dictations"

    public var id: String
    public var text: String
    public var createdAt: Int64
    /// False when the text never reached a text field.
    public var wasInserted: Bool
    /// What was heard, before cleanup. Nil when cleanup changed nothing.
    public var rawText: String?

    public var date: Date { Date(timeIntervalSince1970: Double(createdAt) / 1000) }

    enum CodingKeys: String, CodingKey {
        case id
        case text
        case createdAt = "created_at"
        case wasInserted = "was_inserted"
        case rawText = "raw_text"
    }

    public init(id: String = UUID().uuidString, text: String, createdAt: Int64 = EpochClock.nowMs(), wasInserted: Bool = true, rawText: String? = nil) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.wasInserted = wasInserted
        self.rawText = rawText == text ? nil : rawText
    }
}

// MARK: - Clock

public enum EpochClock {
    /// Current Unix epoch time in milliseconds.
    public static func nowMs() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }
}
