import AVFoundation
import Observation
import UIKit

/// Holds the microphone so the keyboard can dictate in other apps, and answers the keyboard's commands.
@MainActor @Observable
final class MicrophoneSession {
    private(set) var info = SessionInfo()
    var idleLimit: TimeInterval = 15 * 60
    static let longestDictation: TimeInterval = 5 * 60

    /// Turns the samples of one dictation into text.
    var transcribe: @MainActor ([Float]) async throws -> String = { samples in
        let peak = samples.reduce(0) { max($0, abs($1)) }
        return String(format: "OpenWispr heard %.1f seconds, peak %.2f.", Double(samples.count) / AudioTap.sampleRate, peak)
    }

    @ObservationIgnored private let shared: SharedSession?
    @ObservationIgnored private let engine = AVAudioEngine()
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
                if note == AVAudioSession.InterruptionType.began.rawValue { self?.end(message: "Another app is using the microphone.") }
            }
        }
        Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .AVAudioEngineConfigurationChange).map({ _ in () }) {
                self?.restartEngine()
            }
        }
    }

    var isOn: Bool { info.state != .off && info.state != .failed }

    /// True when the keyboard asked for the app in the last 10 seconds. Another app may open the same link.
    var keyboardAsked: Bool {
        guard let command = shared?.command, command.action == .open else { return false }
        return Date().timeIntervalSince(command.issuedAt) < 10
    }

    func start() async {
        guard !isOn else { return }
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
        _ = tap.finish()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        info = SessionInfo(message: message)
        publish()
    }

    private func startEngine() throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .allowBluetoothHFP, .defaultToSpeaker])
        try audio.setActive(true)
        engine.inputNode.removeTap(onBus: 0)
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
            shared?.write(levels: tap.levels)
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
        switch command.action {
        case .open: break
        case .start:
            guard info.state == .ready else { return }
            tap.begin()
            info.state = .listening
            info.commandID = command.id
            publish()
        case .stop: finish(command.id)
        case .cancel:
            guard info.state == .listening, info.commandID == command.id else { return }
            _ = tap.finish()
            ready()
        case .end: end()
        }
    }

    private func finish(_ id: UUID) {
        guard info.state == .listening, info.commandID == id else { return }
        let samples = tap.finish()
        info.state = .working
        publish()
        Task {
            do {
                let text = try await transcribe(samples)
                if !text.isEmpty { try shared?.write(SessionResult(commandID: id, text: text)) }
                if isOn { ready(message: text.isEmpty ? "No words were heard." : nil) }
            } catch {
                if isOn { ready(message: "This could not be turned into text.") }
            }
        }
    }

    private func ready(message: String? = nil) {
        info = SessionInfo(state: .ready, endsAt: Date().addingTimeInterval(idleLimit), message: message)
        publish()
    }
}
