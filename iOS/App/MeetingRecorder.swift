import AVFoundation
import Observation
import OpenWisprKit
import os
import UserNotifications

/// Records people in the room. Audio goes to disk as it arrives; the transcript is made afterwards.
@MainActor @Observable
final class MeetingRecorder {
    enum State: Equatable { case idle, recording, paused, pausedByCall }
    enum Failure: LocalizedError {
        case noAccess, noSpace, noAudio
        var errorDescription: String? {
            switch self {
            case .noAccess: "OpenWispr has no access to the microphone. Allow it in Settings."
            case .noSpace: "Recording needs 500 MB of free space. Free up space, then try again."
            case .noAudio: "The microphone could not start. Try again."
            }
        }
    }

    private(set) var state = State.idle
    private(set) var meetingID: String?
    /// Minutes left before storage runs out. Nil while there is enough.
    private(set) var minutesLeft: Int?
    private(set) var map = VoiceMap()
    /// What was said, as heard so far. Only for reading along; the real transcript is made afterwards.
    private(set) var words = ""

    static let spaceToStart: Int64 = 500_000_000
    static let spaceToStop: Int64 = 200_000_000
    private static let bytesPerMinute: Int64 = 1_920_000

    /// The meeting's ID, and why it stopped if the person did not stop it.
    @ObservationIgnored var stopped: (String, String?) -> Void = { _, _ in }
    @ObservationIgnored var freeSpace: () -> Int64 = {
        (try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? .max
    }

    @ObservationIgnored private let database: DatabaseManager
    @ObservationIgnored private let capture: MeetingCaptureController
    @ObservationIgnored private var engine = AVAudioEngine()
    @ObservationIgnored private let tap = AudioTap()
    @ObservationIgnored private var beat: Task<Void, Never>?
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var pausedAt: Date?
    @ObservationIgnored private var pausedTime: TimeInterval = 0
    @ObservationIgnored private let written = Counter()
    /// Where audio also goes while someone reads along.
    @ObservationIgnored private let reader = OSAllocatedUnfairLock<Reader?>(initialState: nil)

    private struct Reader: Sendable { let id: UUID, audio: AsyncStream<[Int16]>.Continuation }

    /// Samples written so far. Counted on the audio thread.
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func add(_ more: Int) { lock.withLock { count += more } }
        func reset() { lock.withLock { count = 0 } }
        var value: Int { lock.withLock { count } }
    }

    init(database: DatabaseManager) {
        self.database = database
        capture = MeetingCaptureController(database: database)
        capture.setPostMeetingFinalizationRequired(true)
        Task { [weak self] in
            let notes = NotificationCenter.default.notifications(named: AVAudioSession.interruptionNotification).map {
                ($0.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt, $0.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
            }
            for await (type, options) in notes {
                if type == AVAudioSession.InterruptionType.began.rawValue {
                    self?.pause(byCall: true)
                } else if self?.state == .pausedByCall {
                    if AVAudioSession.InterruptionOptions(rawValue: options ?? 0).contains(.shouldResume) { await self?.resume() }
                    if self?.state == .pausedByCall { Self.notify("Recording is paused", "Open OpenWispr to resume.", id: "resume") }
                }
            }
        }
        Task { [weak self] in
            // A headset came or went. Recording goes on with the microphone that is there now.
            for await _ in NotificationCenter.default.notifications(named: .AVAudioEngineConfigurationChange).map({ _ in () }) {
                await self?.restart()
            }
        }
    }

    var isActive: Bool { state != .idle }
    var levels: [Float] { state == .recording ? tap.levels : [] }

    /// Time recorded, without pauses.
    func time(at now: Date = .now) -> TimeInterval { max(0, (pausedAt ?? now).timeIntervalSince(startedAt) - pausedTime) }

    func start() async throws {
        guard state == .idle else { return }
        guard freeSpace() >= Self.spaceToStart else { throw Failure.noSpace }
        guard await AVAudioApplication.requestRecordPermission() else { throw Failure.noAccess }
        guard state == .idle else { return }
        do { try startEngine() } catch { stopEngine(); throw Failure.noAudio }
        let title = "Meeting, \(Date.now.formatted(.dateTime.day().month().hour().minute()))"
        let meeting: Meeting
        do { meeting = try capture.startMeeting(platform: .manual, title: title) } catch { stopEngine(); throw error }
        meetingID = meeting.id
        startedAt = meeting.startedAt.asDate
        pausedAt = nil
        pausedTime = 0
        minutesLeft = nil
        map = VoiceMap()
        words = ""
        written.reset()
        listen()
        state = .recording
        beat = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    }

    func pause(byCall: Bool = false) {
        guard state == .recording else { return }
        stopEngine()
        pausedAt = .now
        state = byCall ? .pausedByCall : .paused
    }

    func resume() async {
        guard state == .paused || state == .pausedByCall, let pausedAt, let meetingID else { return }
        do {
            try startEngine()
        } catch {
            return stopEngine()
        }
        let now = Date.now
        await fillSilence(until: now)
        let from = Int64(pausedAt.timeIntervalSince(startedAt) * 1000), to = Int64(now.timeIntervalSince(startedAt) * 1000)
        let length = Duration.milliseconds(to - from).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide, maximumUnitCount: 2))
        try? database.insertTurn(Turn(meetingID: meetingID, channel: .pause, speakerName: "Pause", startMs: from, endMs: max(from + 1, to), text: "Paused for \(length)"))
        guard state != .idle else { return stopEngine() }
        pausedTime += now.timeIntervalSince(pausedAt)
        self.pausedAt = nil
        listen()
        state = .recording
    }

    /// Keeps `words` up to date until the task is cancelled. Does nothing if iOS has no recognizer for the language.
    func followWords(terms: [String]) async {
        guard let language = await LiveTranscript.language(), !Task.isCancelled else { return }
        let (stream, audio) = AsyncStream<[Int16]>.makeStream()
        let id = UUID(), before = words.isEmpty ? "" : words + " "
        let transcript = LiveTranscript(language: language, terms: terms)
        transcript.heard = { [weak self] in self?.words = Self.recent(before + $0) }
        reader.withLock { $0 = Reader(id: id, audio: audio) }
        for await samples in stream { transcript.add(samples) }
        reader.withLock { if $0?.id == id { $0 = nil } }
        transcript.cancel()
    }

    /// The last few thousand letters. Cuts in large steps, so that the lines on screen rarely move.
    static func recent(_ text: String) -> String {
        let step = 2000, extra = (text.count / step - 1) * step
        return extra > 0 ? String(text.dropFirst(extra).drop { !$0.isWhitespace }.dropFirst()) : text
    }

    func stop(because reason: String? = nil) {
        guard isActive, let meetingID else { return }
        beat?.cancel()
        stopEngine()
        let end = pausedAt ?? .now
        state = .idle
        self.meetingID = nil
        _ = capture.stopMeeting(atMs: Int64(end.timeIntervalSince1970 * 1000))
        // The controller's own low storage stop skips the transcript.
        try? database.setMeetingStatus(id: meetingID, status: .finalizing, endedAt: Int64(end.timeIntervalSince1970 * 1000))
        stopped(meetingID, reason)
    }

    private func listen() {
        tap.begin { [capture, written, reader] samples in
            written.add(samples.count)
            if let audio = reader.withLock({ $0?.audio }) { audio.yield(samples.map { Int16(max(-1, min(1, $0)) * 32_767) }) }
            capture.enqueueRemote(samples)
        }
    }

    private func startEngine() throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .allowBluetoothHFP, .defaultToSpeaker])
        try audio.setActive(true)
        engine.stop()
        engine = AVAudioEngine()
        guard engine.inputNode.outputFormat(forBus: 0).sampleRate > 0 else { throw Failure.noAudio }
        tap.install(on: engine.inputNode)
        engine.prepare()
        try engine.start()
    }

    private func stopEngine() {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        _ = tap.finish()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func restart() async {
        guard state == .recording, !engine.isRunning else { return }
        _ = tap.finish()
        do {
            try startEngine()
            await fillSilence(until: .now)
            if state == .recording { listen() }
        } catch {
            pause(byCall: true)
            Self.notify("Recording is paused", "Open OpenWispr to resume.", id: "resume")
        }
    }

    /// Keeps the file as long as the clock says, so every time in the transcript is true.
    private func fillSilence(until end: Date) async {
        let due = Int(end.timeIntervalSince(startedAt) * CAFWriter.sampleRate)
        let start = startedAt.timeIntervalSince1970 * 1000
        await Task.detached { [capture, written] in
            while written.value < due {
                let step = min(due - written.value, 5 * Int(CAFWriter.sampleRate))
                written.add(step)
                let at = start + Double(written.value) / CAFWriter.sampleRate * 1000
                capture.appendRemote([Float](repeating: 0, count: step), atMs: Int64(at))
            }
        }.value
    }

    private func tick() {
        guard state == .recording else { return }
        map = VoiceMap(live: capture.levels)
        let left = freeSpace() - Self.spaceToStop
        if left <= 0 || !capture.isRecording { return stop(because: "Recording stopped because storage is almost full. Everything until then is saved.") }
        minutesLeft = left < 10 * Self.bytesPerMinute ? Int(max(1, left / Self.bytesPerMinute)) : nil
    }

    /// Never shows what was said, because notices appear on the Lock Screen.
    static func notify(_ title: String, _ body: String, id: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}
