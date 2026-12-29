import Combine
import Foundation

public enum OmiTransportEvent: Sendable {
    /// Bluetooth is ready, so ask again for what is wanted.
    case bluetoothOn
    case bluetoothOff
    case notAllowed
    /// An advertisement was heard. No connection is involved.
    case found(id: UUID, name: String, signal: Int)
    /// The services are discovered, so characteristics can be read.
    case connected(id: UUID, name: String)
    case value(characteristic: String, data: Data)
    case disconnected
}

/// The Bluetooth link to one pendant. It has no way to write a characteristic.
@MainActor
public protocol OmiTransport: AnyObject {
    var onEvent: ((OmiTransportEvent) -> Void)? { get set }
    /// Listens for pendants that advertise, without connecting.
    func scan()
    func stopScan()
    /// Holds a connection to this pendant until `disconnect`.
    func connect(to id: UUID)
    func disconnect()
    func read(_ characteristic: String)
    func setNotifications(_ on: Bool, for characteristic: String)
}

public enum OmiConnectionState: Equatable, Sendable {
    /// No pendant is remembered.
    case off
    /// A pendant is remembered and there is no connection to it.
    case idle
    case searching
    case connecting
    case connected
    /// The connection dropped during a recording.
    case lost
    case bluetoothOff
    case notAllowed
    case unknownFormat
}

/// Why a pendant recording could not start or go on.
public enum OmiFailure: Equatable, Sendable {
    case noAudio
    case bluetoothOff
    case notAllowed
    case unknownFormat
}

/// The user's Omi pendant. There is a connection to it only while Connect Omi reads what it is,
/// and while it records: a connected pendant stores nothing of its own.
@MainActor
public final class OmiPendant: ObservableObject {
    static let pendantIDKey = "omiPendantID"
    static let nameKey = "omiPendantName"
    static let batteryKey = "omiPendantBattery"
    static let silentAfterMs: Int64 = 10_000
    static let noAudioAfterMs: Int64 = 15_000
    static let searchMs: Int64 = 3_000
    static let rescanMs: Int64 = 30_000
    static let nearbyMs: Int64 = 60_000

    @Published public private(set) var state = OmiConnectionState.off
    @Published public private(set) var name: String?
    /// The last known charge.
    @Published public private(set) var battery: Int?
    @Published public private(set) var firmware: String?
    /// The remembered pendant was heard in the last minute.
    @Published public private(set) var nearby = false
    /// A recording was asked for and no audio has arrived yet.
    @Published public private(set) var isStarting = false
    /// True while recording when no audio has arrived for 10 seconds.
    @Published public private(set) var audioSilent = false

    private enum Mode { case idle, setup, recording }

    private let makeTransport: @MainActor () -> any OmiTransport
    /// Made on first use: creating it is what makes macOS ask for Bluetooth.
    private var transport: (any OmiTransport)?
    private let defaults: UserDefaults
    private let clock: @Sendable () -> Int64

    private var mode = Mode.idle
    private var timer: Timer?
    /// When the search, the wait for audio or the current scan began.
    private var sinceMs: Int64 = 0
    private var lastSeenMs: Int64 = 0
    /// What Connect Omi has heard, and the one it picked.
    private var heard: [UUID: (name: String, signal: Int)] = [:]
    private var chosen: UUID?

    private var begin: (() -> (([Float]) -> Void)?)?
    private var failed: ((OmiFailure) -> Void)?
    private var sink: (([Float]) -> Void)?
    private var linked = false
    private var assembler = OmiFrameAssembler()
    private var decoder: OmiOpusDecoder?
    private var lastAudioMs: Int64 = 0
    /// Silence already added for the current disconnection, or nil when there is none.
    private var gap: Int?
    private var activity: (any NSObjectProtocol)?

    public var isRecording: Bool { mode == .recording }
    public var isRemembered: Bool { rememberedID != nil }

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

    // MARK: - Choosing a pendant

    /// The user pressed Connect Omi.
    public func connect() {
        guard state == .off else { return }
        (mode, state, sinceMs, chosen, heard) = (.setup, .searching, clock(), nil, [:])
        updateTimer()
        pursue()
    }

    /// At launch: listens for the pendant the user connected before, and does nothing else.
    public func watch() {
        guard state == .off, isRemembered else { return }
        name = defaults.string(forKey: Self.nameKey)
        battery = defaults.object(forKey: Self.batteryKey) as? Int
        state = .idle
        rest()
    }

    /// The user pressed Forget, or Cancel while choosing.
    public func forget() {
        guard mode != .recording else { return }
        transport?.stopScan()
        transport?.disconnect()
        for key in [Self.pendantIDKey, Self.nameKey, Self.batteryKey] { defaults.removeObject(forKey: key) }
        (mode, state, name, battery, firmware, nearby) = (.idle, .off, nil, nil, nil, false)
        updateTimer()
    }

    // MARK: - Recording

    /// Records the pendant, and only the pendant. `begin` is called with the first audio and
    /// returns where it goes, or nil to give up. `failed` is called after the pendant has stopped.
    func startRecording(begin: @escaping () -> (([Float]) -> Void)?, failed: @escaping (OmiFailure) -> Void) {
        guard mode == .idle, isRemembered else { return }
        transport?.stopScan()
        (mode, state, sinceMs, self.begin, self.failed) = (.recording, .connecting, clock(), begin, failed)
        (isStarting, audioSilent, linked, gap) = (true, false, false, nil)
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Recording from the Omi pendant")
        updateTimer()
        pursue()
    }

    /// Records the pendant into the meeting `meeting` starts when the first audio arrives.
    public func record(
        into controller: MeetingCaptureController,
        meeting: @escaping () -> Meeting?,
        failed: @escaping (OmiFailure) -> Void
    ) {
        startRecording(begin: { [weak controller] in
            guard let controller, let meeting = meeting() else { return nil }
            // One microphone hears everyone, so the speakers have to be told apart.
            try? controller.database.setRoomDiarize(meetingID: meeting.id, enabled: true)
            return { [weak controller] samples in controller?.enqueueYou(samples) }
        }, failed: failed)
    }

    /// Ends a recording, or a wait for its first audio, and lets go of the pendant.
    public func stopRecording() {
        guard mode == .recording else { return }
        if linked { transport?.setNotifications(false, for: OmiProtocol.audioData) }
        fillGap(upTo: clock())
        transport?.disconnect()
        // It was with us a moment ago.
        if linked { (lastSeenMs, nearby) = (clock(), true) }
        (mode, begin, failed, sink, gap, linked) = (.idle, nil, nil, nil, nil, false)
        (isStarting, audioSilent) = (false, false)
        activity.map(ProcessInfo.processInfo.endActivity)
        activity = nil
        if state != .bluetoothOff, state != .notAllowed { state = .idle }
        rest()
    }

    private func fail(_ failure: OmiFailure) {
        let report = failed
        stopRecording()
        report?(failure)
    }

    // MARK: - The link

    private func link() -> any OmiTransport {
        if let transport { return transport }
        let made = makeTransport()
        made.onEvent = { [weak self] event in self?.handle(event) }
        transport = made
        return made
    }

    /// Asks the transport for what the current mode needs.
    private func pursue() {
        switch mode {
        case .idle: if isRemembered { link().scan() }
        case .setup: if let chosen { link().connect(to: chosen) } else { link().scan() }
        case .recording: if let id = rememberedID { link().connect(to: id) }
        }
    }

    /// Between recordings: only listens for advertisements.
    private func rest() {
        sinceMs = clock()
        updateTimer()
        pursue()
    }

    private func handle(_ event: OmiTransportEvent) {
        switch event {
        case .bluetoothOn:
            // The search starts now: macOS may have been asking the user for permission.
            if mode == .setup, chosen == nil { (sinceMs, heard) = (clock(), [:]) }
            guard state == .bluetoothOff || state == .notAllowed else { return pursue() }
            state = switch mode {
            case .idle: isRemembered ? .idle : .off
            case .setup: chosen == nil ? .searching : .connecting
            case .recording: .lost
            }
            pursue()
        case .bluetoothOff:
            (state, nearby) = (.bluetoothOff, false)
            guard mode == .recording else { return }
            if sink == nil { fail(.bluetoothOff) } else { dropped() }
        case .notAllowed:
            (state, nearby) = (.notAllowed, false)
            if mode == .recording { fail(.notAllowed) }
        case let .found(id, name, signal):
            if mode == .setup, chosen == nil {
                heard[id] = (name, max(signal, heard[id]?.signal ?? signal))
            } else if mode == .idle, id == rememberedID {
                (lastSeenMs, nearby) = (clock(), true)
            }
        case let .connected(_, name):
            guard mode != .idle else { return }
            (linked, self.name, state) = (true, name, .connecting)
            transport?.read(OmiProtocol.firmwareRevision)
            transport?.read(OmiProtocol.batteryLevel)
            // Asked last, so the answers above are in when this one is.
            transport?.read(OmiProtocol.audioCodec)
            if mode == .recording { transport?.setNotifications(true, for: OmiProtocol.batteryLevel) }
        case let .value(characteristic, data):
            guard mode != .idle else { return }
            receive(data, from: characteristic)
        case .disconnected:
            guard mode != .idle else { return }
            if mode == .recording {
                dropped()
                state = .lost
            } else {
                linked = false
                state = .connecting
            }
            pursue()
        }
    }

    private func dropped() {
        linked = false
        if sink != nil, gap == nil { gap = 0 }
    }

    private func receive(_ data: Data, from characteristic: String) {
        switch characteristic {
        case OmiProtocol.audioCodec:
            guard let codec = data.first else { return }
            read(codec: codec)
        case OmiProtocol.batteryLevel:
            battery = data.first.map(Int.init)
            if isRemembered { defaults.set(battery, forKey: Self.batteryKey) }
        case OmiProtocol.firmwareRevision:
            firmware = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters)
        case OmiProtocol.audioData:
            receiveAudio(data)
        default:
            break
        }
    }

    private func read(codec: UInt8) {
        let known = codec == OmiProtocol.opusCodecID
        if mode == .recording {
            guard known else { return fail(.unknownFormat) }
            state = .connected
            // A new connection starts new packet numbers and a new decoder.
            assembler = OmiFrameAssembler()
            decoder = OmiOpusDecoder()
            transport?.setNotifications(true, for: OmiProtocol.audioData)
            return
        }
        // Connect Omi has what it came for.
        transport?.disconnect()
        (mode, linked) = (.idle, false)
        guard known, let chosen else {
            state = .unknownFormat
            updateTimer()
            return
        }
        defaults.set(chosen.uuidString, forKey: Self.pendantIDKey)
        defaults.set(name, forKey: Self.nameKey)
        defaults.set(battery, forKey: Self.batteryKey)
        (state, lastSeenMs, nearby) = (.idle, clock(), true)
        rest()
    }

    // MARK: - Audio

    /// Audio is placed by the packet count, 20 ms a frame, so a radio or app stall moves nothing.
    /// The clock measures only the time the connection was down.
    private func receiveAudio(_ packet: Data) {
        guard mode == .recording, let decoder, let frame = assembler.append(packet) else { return }
        let now = clock()
        if sink == nil {
            guard let made = begin?() else { return stopRecording() }
            (sink, isStarting) = (made, false)
        } else {
            fillGap(upTo: now, less: OmiProtocol.samplesPerFrame)
            gap = nil
            addSilence(frame.missing * OmiProtocol.samplesPerFrame)
        }
        lastAudioMs = now
        audioSilent = false
        sink?(decoder.decode(frame.opus))
    }

    private func fillGap(upTo now: Int64, less: Int = 0) {
        guard let added = gap else { return }
        let more = max(0, Int(now - lastAudioMs) * 16 - less - added)
        gap = added + more
        addSilence(more)
    }

    private func addSilence(_ count: Int) {
        // In pieces, so a long gap still rotates audio files and writes draft turns.
        var left = count
        while left > 0 {
            sink?([Float](repeating: 0, count: min(left, 16_000)))
            left -= 16_000
        }
    }

    // MARK: - Time

    private func updateTimer() {
        if mode == .idle, !isRemembered {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            let made = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(made, forMode: .common)
            timer = made
        }
    }

    /// Once a second.
    func tick() {
        let now = clock()
        switch mode {
        case .setup:
            guard chosen == nil, now - sinceMs >= Self.searchMs,
                  let best = heard.max(by: { $0.value.signal < $1.value.signal }) else { return }
            (chosen, name, state) = (best.key, best.value.name, .connecting)
            transport?.stopScan()
            pursue()
        case .idle:
            guard isRemembered else { return }
            let heardLately = state == .idle && now - lastSeenMs < Self.nearbyMs
            if heardLately != nearby { nearby = heardLately }
            // A scan reports a pendant once, so it starts again to hear whether it is still there.
            if now - sinceMs >= Self.rescanMs {
                sinceMs = now
                transport?.stopScan()
                pursue()
            }
        case .recording:
            guard sink != nil else {
                if now - sinceMs >= Self.noAudioAfterMs { fail(.noAudio) }
                return
            }
            let silent = now - lastAudioMs >= Self.silentAfterMs
            if silent != audioSilent { audioSilent = silent }
            fillGap(upTo: now)
        }
    }
}
