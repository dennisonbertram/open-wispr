import Foundation

/// Heights for a live wave that suit the room and the speaker: a quiet voice moves it as much as a loud one.
/// Only the drawing adapts. The recognizers gained nothing from sound that was made louder (measured with
/// `Scripts/bench.sh`, down to 0.3% of full loudness), so the recording stays as it is.
public struct VoiceMeter: Sendable {
    /// In decibels. They carry over to the next dictation, because the room and the person usually stay the same.
    private var room: Float = -55
    private var voice: Float = -25

    public init() {}

    /// Learns from the newest sound. Call it 10 to 30 times a second.
    public mutating func hear(meanSquare: Float) {
        guard meanSquare > 0 else { return } // The microphone is still starting.
        let level = 10 * log10(meanSquare)
        // The room is what remains between words: down quickly, up slowly.
        room = min(-30, max(-66, level < room ? room + (level - room) * 0.3 : min(level, room + 0.1)))
        guard level > room + 8 else { return }
        voice += (level - voice) * (level > voice ? 0.5 : 0.06)
    }

    /// 0 (only the room) to 1 (this person's loud moments).
    public func height(meanSquare: Float) -> Float {
        guard meanSquare > 0 else { return 0 }
        let low = room + 6, high = max(voice, room + 16)
        return min(1, max(0, (10 * log10(meanSquare) - low) / (high - low)))
    }
}
