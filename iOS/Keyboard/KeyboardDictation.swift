import AVFoundation
import Observation
import UIKit

/// The part of the shared type that the text rules need. The app's own type belongs to its database.
public struct DictionaryEntry: Codable, Sendable {
    public var misspelling: String
    public var replacement: String
}

/// One dictation after another, without leaving the app that the person is typing in.
@MainActor @Observable
final class KeyboardDictation {
    enum Stage { case unavailable, ready, starting, listening, writing }
    private(set) var stage = Stage.unavailable
    private(set) var levels = [Float](repeating: 0, count: SharedSession.levelCount)

    /// The text, which is empty if no words were heard and nil after a failure, and what to tell the person.
    @ObservationIgnored var done: (String?, String?) -> Void = { _, _ in }

    /// Another keyboard has taken this one's place.
    @ObservationIgnored var replaced: () -> Void = {}

    /// The words so far, while the person speaks.
    @ObservationIgnored var heard: (String) -> Void = { _ in }

    @ObservationIgnored private let shared: SharedSession
    @ObservationIgnored private var microphone: WebMicrophone?
    @ObservationIgnored private var language: Locale?
    @ObservationIgnored private var next: LiveTranscript?
    @ObservationIgnored private var current: LiveTranscript?
    @ObservationIgnored private var file: CAFWriter?
    @ObservationIgnored private var id = UUID()
    @ObservationIgnored private var meter = VoiceMeter()
    @ObservationIgnored private var limit: Task<Void, Never>?

    /// iOS often puts a new keyboard in place of an old one that is never told it has closed.
    /// The old one must let go of its recognizer: iOS runs only a few, and then refuses every dictation.
    private static weak var inUse: KeyboardDictation?
    private var isInUse: Bool { Self.inUse === self }
    /// Dictations in a row that the recognizer failed.
    private static var failures = 0

    init(shared: SharedSession) { self.shared = shared }

    /// The keyboard is hidden, so nothing waits for the next dictation.
    @ObservationIgnored private var isResting = false

    var isBusy: Bool { [.starting, .listening, .writing].contains(stage) }

    /// Closes the keyboard that was in use before this one.
    func takeOver() {
        isResting = false
        guard !isInUse else { return }
        Self.inUse?.replaced()
        Self.inUse = self
    }

    /// Loads everything when the keyboard appears, so that the first tap is quick too.
    func prepare(in view: UIView) async {
        if stage == .ready, next == nil, let language { next = LiveTranscript(language: language, terms: terms.map(\.replacement)) }
        guard stage == .unavailable, microphone == nil, AVAudioApplication.shared.recordPermission == .granted,
              let language = await LiveTranscript.language(), microphone == nil, isInUse, !isResting else { return }
        self.language = language
        let microphone = WebMicrophone(in: view)
        microphone.receive = { [weak self] in self?.receive($0) }
        self.microphone = microphone
        next = LiveTranscript(language: language, terms: terms.map(\.replacement))
        stage = .ready
    }

    private var terms: [DictionaryEntry] { shared.terms() ?? [] }

    func start() {
        guard stage == .ready, let language else { return }
        id = UUID()
        current = next ?? LiveTranscript(language: language, terms: terms.map(\.replacement))
        next = nil
        current?.heard = { [weak self] in self?.heard($0) }
        file = try? CAFWriter(url: shared.audioURL(id))
        levels = levels.map { _ in 0 }
        stage = .starting
        microphone?.start()
        limit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled, self?.stage == .starting { self?.fail() }
            try? await Task.sleep(for: .seconds(295))
            if !Task.isCancelled { self?.finish() }
        }
    }

    func finish() {
        if stage == .starting { return cancel() }
        guard stage == .listening else { return }
        stage = .writing
        microphone?.stop()
        Task { [id] in // The page answers in 0.2 seconds unless iOS has ended it.
            try? await Task.sleep(for: .seconds(1))
            if id == self.id { write() } // A new dictation may have begun.
        }
    }

    func cancel() {
        guard stage == .starting || stage == .listening else { return }
        reset()
        discard()
        stage = .ready
        microphone?.stop()
    }

    /// Lets go of the recognizer that waits for the next dictation. iOS runs only a few.
    func rest() {
        isResting = true
        next?.cancel()
        next = nil
    }

    func remove() {
        isResting = true
        if stage == .listening { finish() } else { cancel() }
    }

    private func receive(_ event: WebMicrophone.Event) {
        switch event {
        case .started: if stage == .starting { stage = .listening }
        case let .samples(samples):
            guard isBusy, let current else { return }
            current.add(samples)
            try? file?.appendInt16(samples)
            let power = samples.reduce(Float(0)) { $0 + Float($1) * Float($1) } / Float(max(1, samples.count)) / (32768 * 32768)
            meter.hear(meanSquare: power)
            levels.removeFirst()
            levels.append(meter.height(meanSquare: power))
        case .ended: if stage == .starting { fail() } else { write() }
        case .failed: if stage == .starting { fail() }
        }
    }

    /// iOS did not give the microphone. From here on the app is asked.
    private func fail() {
        reset()
        discard()
        microphone?.remove()
        stage = .unavailable
        done(nil, "Tap again to use the microphone in OpenWispr.")
    }

    private func reset() {
        limit?.cancel()
        current?.cancel()
        current = nil
        file = nil
    }

    private func discard() { try? FileManager.default.removeItem(at: shared.audioURL(id)) }

    private func write() {
        guard let current else { return }
        stage = .writing
        limit?.cancel()
        self.current = nil
        file = nil
        Task {
            do {
                let heard = try await current.finish()
                let terms = terms
                let text = PersonalDictionaryEngine.apply(to: DictationTidier.tidy(heard, dictionary: terms).text, entries: terms)
                if !text.isEmpty { try? shared.write(SessionResult(commandID: id, text: text), for: id) }
                discard()
                Self.failures = 0
                done(text, text.isEmpty ? "No words were heard." : nil)
            } catch {
                Self.failures += 1
                done(nil, "This could not be turned into text. It is saved in History.") // The app finds the audio.
            }
            if Self.failures > 1 { // The app has a recognizer of its own.
                microphone?.remove()
                stage = .unavailable
                return
            }
            stage = .ready
            if isInUse, !isResting, let language { next = LiveTranscript(language: language, terms: terms.map(\.replacement)) }
        }
    }
}
