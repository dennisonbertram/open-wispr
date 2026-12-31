import AVFoundation
import Speech

/// Turns speech into text while the person is still speaking, with the recognizer that is part of iOS.
/// It runs outside the keyboard, which has little memory.
@MainActor
final class LiveTranscript {
    static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    enum Failure: Error { case format, tooSlow }

    /// All words so far. The last ones may still change.
    var heard: (String) -> Void = { _ in }

    private let input: AsyncStream<AnalyzerInput>.Continuation
    private var work: Task<String, Error>!

    /// The language to use, or nil if iOS has no recognizer for it on this iPhone.
    static func language() async -> Locale? {
        guard SpeechTranscriber.isAvailable, let wanted = await SpeechTranscriber.supportedLocale(equivalentTo: .current) else { return nil }
        return await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == wanted.identifier(.bcp47) } ? wanted : nil
    }

    /// Starts loading at once. Audio that comes before that is done waits its turn.
    init(language: Locale, terms: [String]) {
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        self.input = input
        work = Task { [weak self] in
            _ = try? await AssetInventory.reserve(locale: language)
            let transcriber = SpeechTranscriber(locale: language, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
            let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
            let best = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: Self.format)
            guard best == Self.format else { throw Failure.format }
            let context = AnalysisContext()
            context.contextualStrings[.general] = terms
            try await analyzer.setContext(context)
            try await analyzer.prepareToAnalyze(in: Self.format)
            async let text = Self.words(from: transcriber) { self?.heard($0) }
            if let last = try await analyzer.analyzeSequence(stream) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return try await text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func words(from transcriber: SpeechTranscriber, report: @MainActor @Sendable (String) -> Void) async throws -> String {
        var sure = ""
        for try await result in transcriber.results {
            let new = String(result.text.characters)
            if result.isFinal { sure += new }
            report(result.isFinal ? sure : sure + new)
        }
        return sure
    }

    func add(_ samples: [Int16]) {
        guard !samples.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.int16ChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        input.yield(AnalyzerInput(buffer: buffer))
    }

    /// Answers within 6 seconds, even if the recognizer never does.
    func finish() async throws -> String {
        input.finish()
        let limit = Task {
            try await Task.sleep(for: .seconds(6))
            work.cancel()
            answer(.failure(Failure.tooSlow))
        }
        defer { limit.cancel() }
        return try await withCheckedThrowingContinuation {
            waiting = $0
            Task { answer(await work.result) }
        }
    }

    private var waiting: CheckedContinuation<String, Error>?
    private func answer(_ result: Result<String, Error>) {
        waiting?.resume(with: result)
        waiting = nil
    }

    /// iOS counts a recognizer that still waits for speech, also when nobody holds it any more.
    deinit {
        input.finish()
        work.cancel()
    }

    func cancel() {
        heard = { _ in }
        input.finish()
        work.cancel()
    }
}
