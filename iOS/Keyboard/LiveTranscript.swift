import AVFoundation
import Speech

/// Turns speech into text while the person is still speaking, with the recognizer that is part of iOS.
/// It runs outside the keyboard, which has little memory.
@MainActor
final class LiveTranscript {
    static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    enum Failure: Error { case format, tooSlow }

    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let work: Task<String, Error>

    /// The language to use, or nil if iOS has no recognizer for it on this iPhone.
    static func language() async -> Locale? {
        guard SpeechTranscriber.isAvailable, let wanted = await SpeechTranscriber.supportedLocale(equivalentTo: .current) else { return nil }
        return await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == wanted.identifier(.bcp47) } ? wanted : nil
    }

    /// Starts loading at once. Audio that comes before that is done waits its turn.
    init(language: Locale, terms: [String]) {
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        self.input = input
        work = Task {
            _ = try? await AssetInventory.reserve(locale: language)
            let transcriber = SpeechTranscriber(locale: language, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
            let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
            let best = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: Self.format)
            guard best == Self.format else { throw Failure.format }
            let context = AnalysisContext()
            context.contextualStrings[.general] = terms
            try await analyzer.setContext(context)
            try await analyzer.prepareToAnalyze(in: Self.format)
            async let text = transcriber.results.reduce(into: "") { if $1.isFinal { $0 += String($1.text.characters) } }
            if let last = try await analyzer.analyzeSequence(stream) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return try await text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func add(_ samples: [Int16]) {
        guard !samples.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.int16ChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        input.yield(AnalyzerInput(buffer: buffer))
    }

    func finish() async throws -> String {
        input.finish()
        let limit = Task { [work] in
            try await Task.sleep(for: .seconds(6))
            work.cancel()
        }
        defer { limit.cancel() }
        return try await work.value
    }

    func cancel() {
        input.finish()
        work.cancel()
    }
}
