import Combine
import Foundation

public enum OmiTransportEvent: Sendable {
    case bluetoothOff
    case notAllowed
    case searching
    case connecting
    /// The services are discovered, so characteristics can be read.
    case connected(id: UUID, name: String)
    case value(characteristic: String, data: Data)
    case disconnected
}

/// The Bluetooth link to one pendant. It has no way to write a characteristic.
@MainActor
public protocol OmiTransport: AnyObject {
    var onEvent: ((OmiTransportEvent) -> Void)? { get set }
    /// Connects to this pendant, or with nil to the first one found. Keeps trying until `disconnect`.
    func connect(to id: UUID?)
    func disconnect()
    func read(_ characteristic: String)
    func setNotifications(_ on: Bool, for characteristic: String)
}

public enum OmiConnectionState: Equatable, Sendable {
    /// The user has not connected a pendant.
    case off
    case bluetoothOff
    case notAllowed
    case searching
    case connecting
    case connected
    case lost
    case unknownFormat(UInt8)
}

/// Keeps the recorded audio as long as the time that passed, by saying where silence belongs.
struct OmiTimeline {
    /// The pendant holds at most 32 frames (0.64 s), so audio that is later than this never comes.
    static let tolerance = 32_000

    let startMs: Int64
    private(set) var written = 0
    /// The next frame is the first of a connection, so everything before it is missing.
    var rejoined = true

    private func behind(atMs now: Int64) -> Int {
        max(0, Int(now - startMs) * 16 - written)
    }

    /// Silence to add in front of a frame that arrived now.
    mutating func silenceBeforeFrame(missingPackets: Int, atMs now: Int64) -> Int {
        let frame = OmiProtocol.samplesPerFrame
        let late = max(0, behind(atMs: now) - frame)
        // Lost packets are placed exactly, but never more than the clock allows: a repeated
        // packet number looks like 65,535 lost ones.
        let lost = min(missingPackets * frame, late + 16_000)
        let silence = rejoined || late > Self.tolerance ? late : lost
        rejoined = false
        written += silence + frame
        return silence
    }

    /// Silence to add while nothing arrives. `final` fills right up to now.
    mutating func silence(atMs now: Int64, final: Bool) -> Int {
        let late = behind(atMs: now)
        guard final || late > Self.tolerance else { return 0 }
        written += late
        return late
    }
}

/// The user's Omi pendant: the connection, and its audio while a meeting is recorded.
@MainActor
public final class OmiPendant: ObservableObject {
    static let pendantIDKey = "omiPendantID"
    static let silentAfterMs: Int64 = 10_000

    @Published public private(set) var state = OmiConnectionState.off
    @Published public private(set) var name: String?
    @Published public private(set) var battery: Int?
    @Published public private(set) var firmware: String?
    /// True while recording when no audio has arrived for 10 seconds.
    @Published public private(set) var audioSilent = false

    private let makeTransport: @MainActor () -> any OmiTransport
    /// Made on first use: creating it is what makes macOS ask for Bluetooth.
    private var transport: (any OmiTransport)?
    private let defaults: UserDefaults
    private let clock: @Sendable () -> Int64

    private var sink: (([Float]) -> Void)?
    private var timeline = OmiTimeline(startMs: 0)
    private var assembler = OmiFrameAssembler()
    private var decoder: OmiOpusDecoder?
    private var lastAudioMs: Int64 = 0
    private var timer: Timer?
    private var activity: (any NSObjectProtocol)?

    public var isRecording: Bool { sink != nil }

    public init(
        defaults: UserDefaults = .standard,
        clock: @escaping @Sendable () -> Int64 = { EpochClock.nowMs() },
        transport: @escaping @MainActor () -> any OmiTransport = { OmiBluetoothTransport() }
    ) {
        self.defaults = defaults
        self.clock = clock
        self.makeTransport = transport
    }

    private var rememberedID: UUID? {
        defaults.string(forKey: Self.pendantIDKey).flatMap(UUID.init(uuidString:))
    }

    // MARK: - Connection

    /// The user pressed Connect.
    public func connect() {
        guard state == .off else { return }
        state = .searching
        link().connect(to: rememberedID)
    }

    /// At launch: reconnects the pendant the user connected before, and nothing else.
    public func reconnectRemembered() {
        guard state == .off, let id = rememberedID else { return }
        state = .connecting
        link().connect(to: id)
    }

    /// The user pressed Disconnect. The pendant is forgotten.
    public func disconnect() {
        if isRecording { transport?.setNotifications(false, for: OmiProtocol.audioData) }
        transport?.disconnect()
        defaults.removeObject(forKey: Self.pendantIDKey)
        (state, name, battery, firmware) = (.off, nil, nil, nil)
    }

    private func link() -> any OmiTransport {
        if let transport { return transport }
        let made = makeTransport()
        made.onEvent = { [weak self] event in self?.handle(event) }
        transport = made
        return made
    }

    private func handle(_ event: OmiTransportEvent) {
        // Events already on their way when the user disconnected.
        guard state != .off else { return }
        switch event {
        case .bluetoothOff:
            state = .bluetoothOff
            battery = nil
        case .notAllowed:
            state = .notAllowed
        case .searching:
            state = .searching
        case .connecting:
            state = name == nil ? .connecting : .lost
        case let .connected(id, name):
            defaults.set(id.uuidString, forKey: Self.pendantIDKey)
            self.name = name
            state = .connecting
            transport?.read(OmiProtocol.audioCodec)
            transport?.read(OmiProtocol.firmwareRevision)
            transport?.read(OmiProtocol.batteryLevel)
            transport?.setNotifications(true, for: OmiProtocol.batteryLevel)
        case let .value(characteristic, data):
            receive(data, from: characteristic)
        case .disconnected:
            state = name == nil ? .connecting : .lost
            battery = nil
            transport?.connect(to: rememberedID)
        }
    }

    private func receive(_ data: Data, from characteristic: String) {
        switch characteristic {
        case OmiProtocol.audioCodec:
            guard let codec = data.first else { return }
            guard codec == OmiProtocol.opusCodecID else {
                state = .unknownFormat(codec)
                return
            }
            state = .connected
            if isRecording { listen() }
        case OmiProtocol.batteryLevel:
            battery = data.first.map(Int.init)
        case OmiProtocol.firmwareRevision:
            firmware = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters)
        case OmiProtocol.audioData:
            receiveAudio(data)
        default:
            break
        }
    }

    // MARK: - Recording

    /// Records the pendant, and only the pendant, into a meeting that has just started.
    public func record(_ meeting: Meeting, into controller: MeetingCaptureController, startMs: Int64? = nil) {
        // One microphone hears everyone, so the speakers have to be told apart.
        try? controller.database.setRoomDiarize(meetingID: meeting.id, enabled: true)
        startAudio(startMs: startMs ?? meeting.startedAt) { [weak controller] samples in
            controller?.enqueueYou(samples)
        }
    }

    func startAudio(startMs: Int64, sink: @escaping ([Float]) -> Void) {
        self.sink = sink
        timeline = OmiTimeline(startMs: startMs)
        lastAudioMs = clock()
        audioSilent = false
        if state == .connected { listen() }
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Recording from the Omi pendant")
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func stopAudio() {
        guard isRecording else { return }
        if state == .connected { transport?.setNotifications(false, for: OmiProtocol.audioData) }
        addSilence(timeline.silence(atMs: clock(), final: true))
        sink = nil
        audioSilent = false
        timer?.invalidate()
        timer = nil
        activity.map(ProcessInfo.processInfo.endActivity)
        activity = nil
    }

    private func listen() {
        // A new connection starts new packet numbers and a new decoder.
        assembler = OmiFrameAssembler()
        decoder = OmiOpusDecoder()
        timeline.rejoined = true
        transport?.setNotifications(true, for: OmiProtocol.audioData)
    }

    private func receiveAudio(_ packet: Data) {
        guard isRecording, let decoder, let frame = assembler.append(packet) else { return }
        let now = clock()
        lastAudioMs = now
        audioSilent = false
        addSilence(timeline.silenceBeforeFrame(missingPackets: frame.missing, atMs: now))
        sink?(decoder.decode(frame.opus))
    }

    func tick() {
        guard isRecording else { return }
        let now = clock()
        let silent = now - lastAudioMs >= Self.silentAfterMs
        if silent != audioSilent { audioSilent = silent }
        // While audio is flowing, a late packet may still be on its way.
        if state != .connected || silent { addSilence(timeline.silence(atMs: now, final: false)) }
    }

    private func addSilence(_ count: Int) {
        // In pieces, so a long gap still rotates audio files and writes draft turns.
        var left = count
        while left > 0 {
            sink?([Float](repeating: 0, count: min(left, 16_000)))
            left -= 16_000
        }
    }
}
