import Foundation

/// How loud each side of a meeting was, four readings a second, from 0 (silence) to 255.
/// It stays with the transcript after the audio itself is deleted.
public struct VoiceLevels: Equatable, Sendable {
    public static let readingsPerSecond = 4
    public private(set) var you: [UInt8] = []
    public private(set) var remote: [UInt8] = []

    private var youSlice = Slice()
    private var remoteSlice = Slice()

    /// Samples of the reading that is still being filled.
    private struct Slice: Equatable, Sendable {
        var sum: Float = 0
        var count = 0
    }

    public init(you: [UInt8] = [], remote: [UInt8] = []) {
        self.you = you
        self.remote = remote
    }

    public var isEmpty: Bool { you.isEmpty && remote.isEmpty }
    public var durationMs: Int64 { Int64(max(you.count, remote.count) * 1000 / Self.readingsPerSecond) }

    public mutating func append(_ samples: [Float], channel: TurnChannel) {
        switch channel {
        case .you: Self.fill(&youSlice, samples, into: &you)
        case .remote: Self.fill(&remoteSlice, samples, into: &remote)
        case .pause: break
        }
    }

    private static func fill(_ slice: inout Slice, _ samples: [Float], into levels: inout [UInt8]) {
        let size = Int(CAFWriter.sampleRate) / readingsPerSecond
        for sample in samples {
            slice.sum += sample * sample
            slice.count += 1
            if slice.count == size {
                levels.append(UInt8(255 * level(meanSquare: slice.sum / Float(size))))
                slice = Slice()
            }
        }
    }

    /// 0 (silence) to 1. -55 dB is a quiet room, -12 dB is a loud voice close to the microphone.
    package static func level(meanSquare: Float) -> Float {
        guard meanSquare > 0 else { return 0 }
        return min(1, max(0, (10 * log10(meanSquare) + 55) / 43))
    }

    /// Measures the saved audio of a meeting, one short file at a time.
    static func measure(directory: URL) -> VoiceLevels {
        var levels = VoiceLevels()
        for channel in [TurnChannel.you, .remote] {
            for file in AudioChunkStore.chunkFiles(in: directory, channel: channel) {
                levels.append(AudioChunkStore.readChunk(file), channel: channel)
            }
        }
        return levels
    }

    /// Measures and saves one meeting while its audio still exists. Slow for long meetings, so call it off the main thread.
    package static func save(meetingID: String, database: DatabaseManager) {
        let audioRoot = DatabaseManager.defaultDataDirectory().appendingPathComponent("audio", isDirectory: true)
        guard let meeting = try? database.meeting(id: meetingID),
              let directory = meeting.audioDirectory(in: audioRoot) else { return }
        let levels = measure(directory: directory)
        guard !levels.isEmpty else { return }
        try? database.saveVoiceLevels(levels, meetingID: meetingID)
    }

    /// Covers meetings recorded before the app measured loudness. Returns true if it added any.
    package static func saveMissing(database: DatabaseManager) -> Bool {
        let ids = (try? database.meetingIDsWithoutVoiceLevels()) ?? []
        ids.forEach { save(meetingID: $0, database: database) }
        return !ids.isEmpty
    }
}

/// Who spoke when, and how loudly, ready to draw: one loudness value per person for each step of the meeting.
public struct VoiceMap: Equatable, Sendable {
    public static let steps = 256
    /// You, then the three others who spoke most. Everyone else shares the last place.
    public static let maxPeople = 4

    public private(set) var people: [String] = []
    /// `steps` values. Each holds the loudness of person 0, 1, 2 and 3.
    public private(set) var voices = [SIMD4<Float>](repeating: .zero, count: steps)
    public private(set) var durationMs: Int64 = 0

    public init() {}

    /// A finished meeting. Without `levels` (older meetings), everyone who speaks is equally loud.
    public init(turns: [Turn], levels: VoiceLevels?) {
        let spoken = turns.filter { $0.channelValue != .pause && $0.endMs > $0.startMs && !$0.text.isEmpty }
        durationMs = max(levels?.durationMs ?? 0, spoken.map(\.endMs).max() ?? 0)
        guard durationMs > 0 else { return }

        var talkTime: [String: Int64] = [:]
        for turn in spoken { talkTime[turn.speakerName, default: 0] += turn.endMs - turn.startMs }
        people = talkTime.keys.sorted {
            if ($0 == "You") != ($1 == "You") { return $0 == "You" }
            return (talkTime[$1]!, $0) < (talkTime[$0]!, $1)
        }

        if spoken.isEmpty, let levels {
            fill(from: levels)
        } else {
            for turn in spoken {
                let person = person(named: turn.speakerName)!
                // A pendant records everyone on the microphone's channel.
                let channel = levels.map { turn.channelValue == .you || $0.remote.isEmpty ? $0.you : $0.remote }
                for step in step(at: turn.startMs)...step(at: turn.endMs - 1) {
                    voices[step][person] = max(voices[step][person], channel.map { loudness($0, step) } ?? 0.7)
                }
            }
        }
        smooth()
    }

    /// A meeting that is still being recorded: your side and the other side.
    public init(live levels: VoiceLevels) {
        // The first seconds do not stretch over the whole width.
        durationMs = max(15_000, levels.durationMs)
        fill(from: levels)
        smooth()
    }

    /// Recent dictations, oldest first. Each is one peak, and longer ones are higher.
    public init(dictations: [Dictation]) {
        let recent = dictations.prefix(12).reversed().map { Float($0.text.split(separator: " ").count) }
        guard let longest = recent.max(), longest > 0 else { return }
        people = ["You"]
        let width = Float(Self.steps) / Float(recent.count)
        for (index, words) in recent.enumerated() {
            for step in Int(Float(index) * width)..<Int(Float(index + 1) * width) {
                let across = (Float(step) + 0.5) / width - Float(index)
                voices[step][0] = sin(.pi * across) * (0.3 + 0.7 * (words / longest).squareRoot())
            }
        }
        smooth()
    }

    /// 0 for you. Colours follow this order everywhere.
    public func person(named name: String) -> Int? {
        people.firstIndex(of: name).map { min($0, Self.maxPeople - 1) }
    }

    private func step(at ms: Int64) -> Int {
        min(Self.steps - 1, max(0, Int(ms * Int64(Self.steps) / durationMs)))
    }

    private mutating func fill(from levels: VoiceLevels) {
        for step in 0..<Self.steps {
            let you = loudness(levels.you, step), remote = loudness(levels.remote, step)
            voices[step][0] = you
            voices[step][1] = remote
        }
    }

    /// Average loudness during one step of the meeting.
    private func loudness(_ channel: [UInt8], _ step: Int) -> Float {
        let perStep = Double(durationMs) * Double(VoiceLevels.readingsPerSecond) / 1000 / Double(Self.steps)
        let first = Int(Double(step) * perStep)
        guard first < channel.count else { return 0 }
        let slice = channel[first..<min(channel.count, max(first + 1, Int(Double(step + 1) * perStep)))]
        return Float(slice.reduce(0) { $0 + Int($1) }) / Float(slice.count) / 255
    }

    /// Rounds the steps into hills and makes the loudest one fill the height.
    private mutating func smooth() {
        let reach = 15
        let weights = (-reach...reach).map { exp(-Float($0 * $0) / 70) }
        let raw = voices
        for step in raw.indices {
            var sum = SIMD4<Float>.zero
            for offset in -reach...reach where raw.indices.contains(step + offset) {
                sum += raw[step + offset] * weights[offset + reach]
            }
            voices[step] = sum / weights.reduce(0, +)
        }
        let loudest = voices.reduce(Float(0)) { max($0, $1.max()) }
        if loudest > 0.05 { voices = voices.map { $0 * (0.85 / loudest) } }
    }
}
