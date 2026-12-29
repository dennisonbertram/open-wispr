import Foundation

/// Heights for a live wave that suit the room and the speaker: a quiet voice moves it as much as a loud one.
/// Only the drawing adapts. The recognizers gained nothing from sound that was made louder (measured with
/// `Scripts/bench.sh`, down to 0.3% of full loudness), so the recording stays as it is.
public struct VoiceMeter: Sendable {
    /// In decibels, and nil until the first sound. They carry over to the next dictation, because the room and the
    /// person usually stay the same.
    private var room: Float?
    private var voice: Float = 0

    public init() {}

    /// Learns from the newest sound. Call it 10 to 30 times a second.
    public mutating func hear(meanSquare: Float) {
        guard meanSquare > 0 || room != nil else { return } // The microphone is still starting.
        let level = Self.decibels(meanSquare)
        guard let before = room else {
            room = min(level, -45) // The first sound may be a word already.
            voice = min(level, -45) + 16 // Expect a quiet voice; a louder one is learned at once.
            return
        }
        // The room is what remains between words: down quickly, up slowly. While somebody speaks it hardly rises,
        // or a long sentence would count as a louder room and the wave would shrink.
        let rise: Float = level > before + 8 ? 0.005 : 0.03
        let room = min(-20, level < before ? before + (level - before) * 0.3 : min(level, before + rise))
        self.room = room
        guard level > room + 8 else { return }
        voice += (level - voice) * (level > voice ? 0.5 : 0.06)
    }

    private static func decibels(_ meanSquare: Float) -> Float {
        meanSquare > 0 ? min(0, max(-66, 10 * log10(meanSquare))) : -66 // Quieter than any room.
    }

    /// 0 (only the room) to 1 (this person's loud moments).
    public func height(meanSquare: Float) -> Float {
        guard let room else { return 0 }
        let low = room + 6, high = max(voice, room + 16)
        return min(1, max(0, (Self.decibels(meanSquare) - low) / (high - low)))
    }
}
