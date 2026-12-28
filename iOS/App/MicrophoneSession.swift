import AVFoundation
import OpenWisprKit
import Observation
import UIKit

/// Holds the microphone so the keyboard can dictate in other apps, and answers the keyboard's commands.
@MainActor @Observable
final class MicrophoneSession {
    private(set) var info = SessionInfo()
    var idleLimit: TimeInterval = 15 * 60
    static let longestDictation: TimeInterval = 5 * 60

    /// Turns one dictation into text. The audio is already saved under its ID.
    @ObservationIgnored var transcribe: (UUID, [Float]) async throws -> String = { _, _ in "" }
    @ObservationIgnored var discard: (UUID) -> Void = { _ in }
    /// A dictation was cut off. Its audio is saved.
    @ObservationIgnored var cutOff: () -> Void = {}
    /// Setup's practice field gets its text here. It never reaches the keyboard or History.
    private(set) var practiceText: String?
    @ObservationIgnored private var practiceID: UUID?
    @ObservationIgnored private var file: CAFWriter?
    private(set) var levels = [Float](repeating: 0, count: SharedSession.levelCount)

    @ObservationIgnored private let shared: SharedSession?
    @ObservationIgnored private var engine = AVAudioEngine()
    @ObservationIgnored private let tap = AudioTap()
    @ObservationIgnored private var beat: Task<Void, Never>?
    @ObservationIgnored private var lastCommand: SessionCommand?

    init(shared: SharedSession? = .live) {
        self.shared = shared
        publish()
        Task { [weak self] in
            for await _ in DarwinSignal.listen() { self?.handleCommand() }
        }
        Task { [weak self] in
            for await note in NotificationCenter.default.notifications(named: AVAudioSession.interruptionNotification).map({ $0.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt }) {
                if note == AVAudioSession.InterruptionType.began.rawValue, self?.isOn == true { self?.end(message: "Another app is using the microphone.") }
            }
        }
        Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .AVAudioEngineConfigurationChange).map({ _ in () }) {
                self?.restartEngine()
            }
        }
    }

    var isOn: Bool { [.ready, .listening, .working].contains(info.state) }

    /// While a meeting is recorded the keyboard says so and dictation is unavailable.
    func setMeeting(_ isRecording: Bool) {
        if isRecording {
            if isOn { end() }
            info = SessionInfo(state: .meeting)
            beat = Task { [weak self] in
                while !Task.isCancelled {
                    self?.publish()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        } else if info.state == .meeting {
            beat?.cancel()
            info = SessionInfo()
        }
        publish()
    }

    /// True when the keyboard asked for the app in the last 10 seconds. Another app may open the same link.
    var keyboardAsked: Bool {
        guard let command = shared?.command, command.action == .open else { return false }
        return Date().timeIntervalSince(command.issuedAt) < 10
    }

    func start() async {
        guard !isOn, info.state != .meeting else { return }
        guard await AVAudioApplication.requestRecordPermission() else {
            info = SessionInfo(state: .failed, message: "OpenWispr has no access to the microphone.")
            return publish()
        }
        do {
            try startEngine()
            info = SessionInfo(state: .ready, endsAt: Date().addingTimeInterval(idleLimit))
            publish()
            beat = Task { [weak self] in
                while !Task.isCancelled {
                    self?.tick()
                    try? await Task.sleep(for: .milliseconds(self?.info.state == .listening ? 50 : 1000))
                }
            }
        } catch {
            info = SessionInfo(state: .failed, message: "The microphone could not start. Try again.")
            publish()
        }
    }

    func end(message: String? = nil) {
        beat?.cancel()
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        save()
        file = nil
        _ = tap.finish()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        let wasListening = info.state == .listening
        info = SessionInfo(message: message)
        publish()
        if wasListening { cutOff() }
    }

    private func startEngine() throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .allowBluetoothHFP, .defaultToSpeaker])
        try audio.setActive(true)
        // A used engine keeps the audio format of its last session and stops the app if that has changed.
        engine.stop()
        engine = AVAudioEngine()
        guard engine.inputNode.outputFormat(forBus: 0).sampleRate > 0 else { throw CocoaError(.featureUnsupported) }
        tap.install(on: engine.inputNode)
        engine.prepare()
        try engine.start()
    }

    private func restartEngine() {
        guard isOn, !engine.isRunning else { return }
        do { try startEngine() } catch { end(message: "The microphone stopped. Try again.") }
    }

    private func tick() {
        if let endsAt = info.endsAt, endsAt < Date(), info.state == .ready { return end() }
        if info.state == .listening {
            levels = tap.levels
            shared?.write(levels: levels)
            save()
            if tap.seconds >= Self.longestDictation, let id = info.commandID { finish(id) }
        }
        if Date().timeIntervalSince(info.heartbeat) >= 1 { publish(); shared?.clearOldResult() }
    }

    private func publish() {
        info.heartbeat = Date()
        try? shared?.write(info)
    }

    func handleCommand() {
        guard let command = shared?.command, command != lastCommand, command.version == SharedSession.version,
              Date().timeIntervalSince(command.issuedAt) < 5 else { return }
        lastCommand = command
        guard info.state != .meeting else { return }
        switch command.action {
        case .open: break
        case .start:
            begin(command.id)
        case .stop: finish(command.id)
        case .cancel:
            cancel(command.id)
        case .end: end()
        }
    }

    /// Starts listening for the keyboard that opened the app, so the person only has to go back and speak.
    func startForKeyboard() {
        guard keyboardAsked, let command = shared?.command else { return }
        begin(command.id)
    }

    func startPractice() {
        guard info.state == .ready else { return }
        practiceText = nil
        let id = UUID()
        practiceID = id
        begin(id)
    }

    func finishPractice() { if let practiceID { finish(practiceID) } }

    private func begin(_ id: UUID) {
        guard info.state == .ready else { return }
        tap.begin()
        file = try? CAFWriter(url: Self.audioURL(id))
        info.state = .listening
        info.commandID = id
        info.message = nil
        publish()
    }

    private func cancel(_ id: UUID) {
        guard info.state == .listening, info.commandID == id else { return }
        _ = tap.finish()
        file = nil
        discard(id)
        ready()
    }

    /// Audio reaches the disk while the person speaks, so nothing is lost if iOS ends the app.
    private func save() {
        guard let file else { return }
        try? file.append(tap.samples(after: Int(file.framesWritten)))
    }

    nonisolated static func audioURL(_ id: UUID) -> URL {
        DatabaseManager.defaultDataDirectory().appending(path: "Dictations/\(id.uuidString).caf")
    }

    private func finish(_ id: UUID) {
        guard info.state == .listening, info.commandID == id else { return }
        save()
        file = nil
        let samples = tap.finish()
        info.state = .working
        publish()
        Task {
            // Keeps iOS from pausing the app if the session ends while the text is being written.
            let background = UIApplication.shared.beginBackgroundTask()
            defer { UIApplication.shared.endBackgroundTask(background) }
            var message: String?
            do {
                let text = try await transcribe(id, samples)
                if id == practiceID {
                    practiceText = text.isEmpty ? nil : text
                    discard(id)
                } else if !text.isEmpty {
                    try shared?.write(SessionResult(commandID: id, text: text))
                }
                if text.isEmpty { message = "No words were heard." }
            } catch {
                if id == practiceID { discard(id) }
                message = "This could not be turned into text. It is saved in History."
            }
            if info.state == .working { ready(message: message) }
        }
    }

    /// True while `id` is practice, which is never kept.
    func isPractice(_ id: UUID) -> Bool { id == practiceID }

    private func ready(message: String? = nil) {
        info = SessionInfo(state: .ready, endsAt: Date().addingTimeInterval(idleLimit), message: message)
        publish()
    }
}
