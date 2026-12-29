import AVFoundation
import XCTest
@testable import OpenWisprCore
@testable import OpenWisprKit

/// A pendant that does what the test says, and notes everything it is asked to do.
@MainActor
private final class FakePendantTransport: OmiTransport {
    var onEvent: ((OmiTransportEvent) -> Void)?
    /// Whether a connection is being held.
    var holding = false
    var connects: [UUID] = []
    var scans = 0
    var reads: [String] = []
    var subscribed: [String] = []
    var unsubscribed: [String] = []
    let id = UUID()
    var codec: UInt8 = 21
    private var packetID: UInt16 = 65_500

    func scan() { scans += 1 }
    func stopScan() {}
    func connect(to id: UUID) {
        holding = true
        connects.append(id)
    }
    func disconnect() { holding = false }
    func read(_ characteristic: String) {
        reads.append(characteristic)
        switch characteristic {
        case OmiProtocol.audioCodec: send(Data([codec]), characteristic)
        case OmiProtocol.batteryLevel: send(Data([80]), characteristic)
        default: send(Data("3.0.21".utf8), characteristic)
        }
    }
    func setNotifications(_ on: Bool, for characteristic: String) {
        if on { subscribed.append(characteristic) } else { unsubscribed.append(characteristic) }
    }

    func advertise(_ id: UUID? = nil, signal: Int = -50) { onEvent?(.found(id: id ?? self.id, name: "Omi 0000", signal: signal)) }
    func arrive() { onEvent?(.connected(id: id, name: "Omi 0000")) }
    func drop() { onEvent?(.disconnected) }
    private func send(_ data: Data, _ characteristic: String) {
        onEvent?(.value(characteristic: characteristic, data: data))
    }

    /// One frame in the pendant's notification format, split into `pieces`.
    func audio(_ frame: Data = Data([0xb8, 0, 0]), pieces: Int = 1, lost: Bool = false) {
        let size = max(1, (frame.count + pieces - 1) / pieces)
        for (index, start) in stride(from: 0, to: frame.count, by: size).enumerated() {
            let header = Data([UInt8(packetID & 0xff), UInt8(packetID >> 8), UInt8(index)])
            packetID &+= 1
            if !lost { send(header + frame.dropFirst(start).prefix(size), OmiProtocol.audioData) }
        }
    }
}

private final class Time: @unchecked Sendable {
    var now: Int64 = 1_000_000
}

private struct WindowTranscriber: DictationTranscribing {
    func transcribe(samples: [Float]) async throws -> String { "words" }
}

@MainActor
final class OmiPendantTests: XCTestCase {
    private let time = Time()
    private let transport = FakePendantTransport()
    private let defaults = UserDefaults(suiteName: "omi-tests-\(UUID().uuidString)")!
    private var samples: [Float] = []
    private var failures: [OmiFailure] = []
    private var made = 0

    private func makePendant() -> OmiPendant {
        let time = time
        return OmiPendant(defaults: defaults, clock: { time.now }) { [transport] in
            self.made += 1
            return transport
        }
    }

    private func pass(_ seconds: Int, _ pendant: OmiPendant) {
        for _ in 0..<seconds {
            time.now += 1000
            pendant.tick()
        }
    }

    /// A pendant the user has connected once.
    private func chosenPendant() -> OmiPendant {
        let pendant = makePendant()
        pendant.connect()
        transport.advertise()
        pass(3, pendant)
        transport.arrive()
        return pendant
    }

    private func start(_ pendant: OmiPendant) {
        pendant.startRecording(begin: { [unowned self] in { self.samples += $0 } }, failed: { [unowned self] in failures.append($0) })
        transport.arrive()
    }

    private func recording() -> OmiPendant {
        let pendant = chosenPendant()
        start(pendant)
        return pendant
    }

    /// Sends frames 20 ms apart. The assembler gives out a frame when the next one starts.
    private func stream(_ count: Int, pieces: Int = 1) {
        for _ in 0..<count {
            time.now += 20
            transport.audio(pieces: pieces)
        }
    }

    func testNothingTouchesBluetoothBeforeConnect() {
        let pendant = makePendant()
        pendant.watch()
        pendant.tick()
        XCTAssertEqual(made, 0)
        XCTAssertEqual(pendant.state, .off)
    }

    func testConnectReadsAndLetsGo() {
        let pendant = chosenPendant()
        XCTAssertFalse(transport.holding)
        XCTAssertEqual(pendant.state, .idle)
        XCTAssertTrue(pendant.nearby)
        XCTAssertEqual(pendant.battery, 80)
        XCTAssertEqual(pendant.firmware, "3.0.21")
        XCTAssertTrue(transport.subscribed.isEmpty)

        // A later launch knows the pendant and only listens for it.
        let later = makePendant()
        later.watch()
        XCTAssertEqual(later.battery, 80)
        XCTAssertFalse(later.nearby)
        pass(100, later)
        transport.advertise()
        XCTAssertTrue(later.nearby)
        XCTAssertFalse(transport.holding)
        XCTAssertEqual(transport.connects, [transport.id])
    }

    func testForgetStopsListening() {
        let pendant = chosenPendant()
        pendant.forget()
        XCTAssertEqual(pendant.state, .off)
        XCTAssertFalse(pendant.isRemembered)
        let scans = transport.scans
        pass(100, pendant)
        XCTAssertEqual(transport.scans, scans)
    }

    func testTheStrongestPendantIsTakenAfterThreeSeconds() {
        let pendant = makePendant()
        pendant.connect()
        let near = UUID()
        transport.advertise(signal: -80)
        transport.advertise(near, signal: -40)
        pass(2, pendant)
        XCTAssertTrue(transport.connects.isEmpty)
        pass(1, pendant)
        XCTAssertEqual(transport.connects, [near])
    }

    func testLeavingAndReturning() {
        let pendant = chosenPendant()
        let scans = transport.scans
        pass(61, pendant)
        XCTAssertFalse(pendant.nearby)
        XCTAssertGreaterThanOrEqual(transport.scans - scans, 2)
        transport.advertise(UUID())
        XCTAssertFalse(pendant.nearby)
        transport.advertise()
        XCTAssertTrue(pendant.nearby)
        XCTAssertFalse(transport.holding)
    }

    func testTheMeetingBeginsWithTheFirstAudio() {
        let pendant = chosenPendant()
        var began = 0
        pendant.startRecording(begin: { began += 1; return { _ in } }, failed: { _ in })
        XCTAssertTrue(pendant.isStarting)
        XCTAssertEqual(pendant.state, .connecting)
        transport.arrive()
        XCTAssertEqual(began, 0)
        stream(3)
        XCTAssertEqual(began, 1)
        XCTAssertFalse(pendant.isStarting)
        pendant.stopRecording()
        XCTAssertFalse(transport.holding)
    }

    func testNoAudioFor15SecondsGivesUp() {
        let pendant = chosenPendant()
        var began = false
        pendant.startRecording(begin: { began = true; return nil }, failed: { [unowned self] in failures.append($0) })
        pass(14, pendant)
        XCTAssertTrue(transport.holding)
        pass(1, pendant)
        XCTAssertEqual(failures, [.noAudio])
        XCTAssertFalse(began)
        XCTAssertFalse(transport.holding)
        XCTAssertFalse(pendant.isRecording)
    }

    /// Every way a recording ends: stopped (the app does the same for sleep, quit and a full
    /// disk), refused by the app, an unreadable format, and Bluetooth refused or off.
    func testEveryEndLetsGoOfThePendant() {
        let pendant = chosenPendant()
        start(pendant)
        stream(3)
        pendant.stopRecording()
        XCTAssertFalse(transport.holding)

        pendant.startRecording(begin: { nil }, failed: { _ in })
        transport.arrive()
        stream(3)
        XCTAssertFalse(transport.holding)

        transport.codec = 20
        start(pendant)
        XCTAssertEqual(failures, [.unknownFormat])
        XCTAssertFalse(transport.holding)
        transport.codec = 21

        for event in [OmiTransportEvent.notAllowed, .bluetoothOff] {
            start(pendant)
            transport.onEvent?(event)
            XCTAssertFalse(pendant.isRecording)
            XCTAssertFalse(transport.holding)
            transport.onEvent?(.bluetoothOn)
        }
        XCTAssertEqual(failures, [.unknownFormat, .notAllowed, .bluetoothOff])
    }

    func testLostPacketsBecomeSilence() {
        let pendant = recording()
        stream(10)
        for _ in 0..<5 { transport.audio(lost: true) }
        stream(11)
        XCTAssertEqual(samples.count, 25 * 320)
        pendant.stopRecording()
    }

    func testAStallMovesNothing() {
        let pendant = recording()
        stream(10)
        // Nothing arrives for 4 seconds, then everything at once.
        time.now += 4000
        for _ in 0..<200 { transport.audio() }
        stream(10)
        pendant.stopRecording()
        XCTAssertEqual(samples.count, 219 * 320)
    }

    func testFragmentedFramesAreJoined() {
        var assembler = OmiFrameAssembler()
        XCTAssertNil(assembler.append(Data([0, 0, 0, 1, 2])))
        XCTAssertNil(assembler.append(Data([1, 0, 1, 3])))
        XCTAssertEqual(assembler.append(Data([2, 0, 0, 4])), .init(opus: Data([1, 2, 3]), missing: 0))
        // A repeated number is not 65,535 lost packets.
        XCTAssertEqual(assembler.append(Data([2, 0, 0, 5]))?.missing, 0)
        let pendant = recording()
        stream(20, pieces: 3)
        XCTAssertEqual(samples.count, 19 * 320)
        pendant.stopRecording()
    }

    func testDisconnectionAndReturnKeepTheTime() {
        let pendant = recording()
        stream(50)
        transport.drop()
        pass(15, pendant)
        XCTAssertEqual(pendant.state, .lost)
        XCTAssertTrue(pendant.audioSilent)
        XCTAssertTrue(transport.holding)
        transport.arrive()
        XCTAssertEqual(transport.subscribed.filter { $0 == OmiProtocol.audioData }.count, 2)
        stream(50)
        XCTAssertFalse(pendant.audioSilent)
        pendant.stopRecording()
        XCTAssertEqual(samples.count, 17_000 * 16, accuracy: 1280)
    }

    /// The pendant holds recordings. OpenWispr only listens: the transport has no write, and
    /// these are the only reads and subscriptions a whole session asks for.
    func testOnlyListensToThePendant() throws {
        let pendant = recording()
        stream(10)
        transport.drop()
        transport.arrive()
        stream(10)
        pendant.stopRecording()
        pendant.forget()
        XCTAssertEqual(Set(transport.subscribed + transport.unsubscribed), [OmiProtocol.audioData, OmiProtocol.batteryLevel])
        XCTAssertEqual(Set(transport.reads), [OmiProtocol.audioCodec, OmiProtocol.batteryLevel, OmiProtocol.firmwareRevision])

        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/OpenWisprKit/Omi").standardized
        for file in try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil) {
            let code = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(code.contains("writeValue"), file.lastPathComponent)
            XCTAssertFalse(code.contains("30295781"), file.lastPathComponent)
        }
    }

    func testAMeetingFromStartToFinish() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("openwispr-omi-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try DatabaseManager(url: root.appendingPathComponent("openwispr.sqlite"))
        let time = time
        let controller = MeetingCaptureController(database: database, dataRoot: root, clock: { time.now })
        let pendant = chosenPendant()
        pendant.record(into: controller, meeting: { try? controller.startMeeting(platform: .omi, title: "Omi Recording") }, failed: { _ in })
        transport.arrive()
        XCTAssertNil(controller.activeMeetingID)
        stream(300)
        transport.drop()
        pass(12, pendant)
        transport.arrive()
        stream(300)
        pendant.stopRecording()
        let stopped = try XCTUnwrap(controller.stopMeeting(reason: .userStopped))

        XCTAssertEqual(Double(try XCTUnwrap(stopped.durationMs)), 24_000, accuracy: 100)
        XCTAssertTrue(stopped.roomDiarize)
        XCTAssertEqual(stopped.platformValue, .omi)
        let audio = try controller.readAudio(meetingID: stopped.id, channel: .you)
        XCTAssertEqual(audio.count, 24_000 * 16, accuracy: 1600)
        XCTAssertTrue(try controller.readAudio(meetingID: stopped.id, channel: .remote).isEmpty)
        XCTAssertTrue(try database.turns(meetingID: stopped.id).allSatisfy { $0.speakerName == "Speaker" })

        // Speakers are told apart, and the one who talks longest is not taken to be the user.
        let diarizer = FakeDiarizer(segments: [
            DiarizedSegment(clusterID: "a", startMs: 0, endMs: 20_000, embedding: [1, 0]),
            DiarizedSegment(clusterID: "b", startMs: 20_000, endMs: 24_000, embedding: [0, 1])
        ])
        let post = PostMeetingDiarizer(database: database, diarizer: diarizer, transcriber: WindowTranscriber())
        let processed = await post.processMeeting(meetingID: stopped.id, remoteSamples: [], youSamples: audio)
        XCTAssertTrue(processed)
        let again = await post.applyRoomDiarization(meetingID: stopped.id, micSamples: audio)
        XCTAssertFalse(again)
        XCTAssertEqual(try database.turns(meetingID: stopped.id).map(\.speakerName), ["Speaker 1", "Speaker 2"])
    }

    func testAppleDecodesAnOpusFrame() throws {
        let decoder = try XCTUnwrap(OmiOpusDecoder())
        let frames = try opusFrames((0..<16_000).map { 0.3 * sin(Float($0) * 2 * .pi * 440 / 16_000) })
        let decoded = frames.flatMap { decoder.decode($0) }
        XCTAssertEqual(decoded.count, frames.count * 320)
        XCTAssertGreaterThan(decoded.map { $0 * $0 }.reduce(0, +) / Float(decoded.count), 0.01)
    }

    private func opusFrames(_ samples: [Float]) throws -> [Data] {
        var description = AudioStreamBasicDescription(
            mSampleRate: 16_000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: 320, mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0
        )
        let opus = try XCTUnwrap(AVAudioFormat(streamDescription: &description))
        let pcm = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let converter = try XCTUnwrap(AVAudioConverter(from: pcm, to: opus))
        let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(samples.count)))
        input.frameLength = input.frameCapacity
        for (index, sample) in samples.enumerated() { input.floatChannelData![0][index] = sample }
        let output = AVAudioCompressedBuffer(format: opus, packetCapacity: 100, maximumPacketSize: 1500)
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = input
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            defer { pending = nil }
            status.pointee = pending == nil ? .endOfStream : .haveData
            return pending
        }
        XCTAssertNil(error)
        return (0..<Int(output.packetCount)).map { index in
            let packet = output.packetDescriptions![index]
            return Data(bytes: output.data + Int(packet.mStartOffset), count: Int(packet.mDataByteSize))
        }
    }
}
