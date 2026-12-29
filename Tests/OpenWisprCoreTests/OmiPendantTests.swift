import AVFoundation
import XCTest
@testable import OpenWisprCore
@testable import OpenWisprKit

/// A pendant that does what the test says, and notes everything it is asked to do.
@MainActor
private final class FakePendantTransport: OmiTransport {
    var onEvent: ((OmiTransportEvent) -> Void)?
    var connects: [UUID?] = []
    var reads: [String] = []
    var subscribed: [String] = []
    var unsubscribed: [String] = []
    let id = UUID()
    var codec: UInt8 = 21
    private var packetID: UInt16 = 0

    func connect(to id: UUID?) {
        connects.append(id)
        onEvent?(.connecting)
    }
    func disconnect() {}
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
    private var samples: [Float] = []
    private var made = 0

    private func makePendant() -> OmiPendant {
        let defaults = UserDefaults(suiteName: "omi-tests-\(UUID().uuidString)")!
        let time = time
        return OmiPendant(defaults: defaults, clock: { time.now }) { [transport] in
            self.made += 1
            return transport
        }
    }

    private func recording() -> OmiPendant {
        let pendant = makePendant()
        pendant.connect()
        transport.arrive()
        pendant.startAudio(startMs: time.now) { [unowned self] in samples += $0 }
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
        pendant.reconnectRemembered()
        XCTAssertEqual(made, 0)
        XCTAssertEqual(pendant.state, .off)
    }

    func testConnectRecordAndForget() {
        let pendant = recording()
        XCTAssertEqual(pendant.state, .connected)
        XCTAssertEqual(pendant.battery, 80)
        XCTAssertEqual(pendant.firmware, "3.0.21")
        stream(51)
        XCTAssertEqual(samples.count, 50 * 320, accuracy: 640)
        pendant.stopAudio()
        XCTAssertEqual(samples.count, 51 * 20 * 16)
        pendant.disconnect()
        XCTAssertEqual(pendant.state, .off)
        pendant.reconnectRemembered()
        XCTAssertEqual(transport.connects, [nil])
    }

    func testReconnectsOnlyTheChosenPendant() {
        let pendant = makePendant()
        pendant.connect()
        transport.arrive()
        transport.drop()
        XCTAssertEqual(pendant.state, .lost)
        XCTAssertEqual(transport.connects, [nil, transport.id])
    }

    func testLostPacketsBecomeSilence() {
        let pendant = recording()
        stream(10)
        for _ in 0..<5 { time.now += 20; transport.audio(lost: true) }
        stream(10)
        pendant.stopAudio()
        XCTAssertEqual(samples.count, 25 * 320)
    }

    func testFragmentedFramesAreJoined() {
        var assembler = OmiFrameAssembler()
        XCTAssertNil(assembler.append(Data([0, 0, 0, 1, 2])))
        XCTAssertNil(assembler.append(Data([1, 0, 1, 3])))
        XCTAssertEqual(assembler.append(Data([2, 0, 0, 4])), .init(opus: Data([1, 2, 3]), missing: 0))
        let pendant = recording()
        stream(20, pieces: 3)
        pendant.stopAudio()
        XCTAssertEqual(samples.count, 20 * 320)
    }

    func testDisconnectionAndReturnKeepTheTime() {
        let pendant = recording()
        stream(50)
        transport.drop()
        for _ in 0..<15 {
            time.now += 1000
            pendant.tick()
        }
        XCTAssertEqual(pendant.state, .lost)
        XCTAssertTrue(pendant.audioSilent)
        transport.arrive()
        XCTAssertEqual(transport.subscribed.filter { $0 == OmiProtocol.audioData }.count, 2)
        stream(50)
        XCTAssertFalse(pendant.audioSilent)
        pendant.stopAudio()
        XCTAssertEqual(samples.count, 17_000 * 16, accuracy: 640)
    }

    func testARepeatedPacketDoesNotAddMinutesOfSilence() {
        var timeline = OmiTimeline(startMs: 0)
        _ = timeline.silenceBeforeFrame(missingPackets: 0, atMs: 20)
        XCTAssertLessThanOrEqual(timeline.silenceBeforeFrame(missingPackets: 65_535, atMs: 40), 16_000)
    }

    func testUnknownFormatIsNotRecorded() {
        transport.codec = 20
        let pendant = recording()
        XCTAssertEqual(pendant.state, .unknownFormat(20))
        XCTAssertFalse(transport.subscribed.contains(OmiProtocol.audioData))
    }

    func testBluetoothOff() {
        let pendant = makePendant()
        pendant.connect()
        transport.onEvent?(.bluetoothOff)
        XCTAssertEqual(pendant.state, .bluetoothOff)
    }

    /// The pendant holds recordings. OpenWispr only listens: the transport has no write, and
    /// these are the only reads and subscriptions a whole session asks for.
    func testOnlyListensToThePendant() throws {
        let pendant = recording()
        stream(10)
        transport.drop()
        transport.arrive()
        stream(10)
        pendant.stopAudio()
        pendant.disconnect()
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
        let pendant = makePendant()
        pendant.connect()
        transport.arrive()
        let meeting = try controller.startMeeting(platform: .omi, title: "Omi Recording")
        pendant.record(meeting, into: controller)
        stream(300)
        transport.drop()
        for _ in 0..<12 {
            time.now += 1000
            pendant.tick()
        }
        transport.arrive()
        stream(300)
        pendant.stopAudio()
        let stopped = try XCTUnwrap(controller.stopMeeting(reason: .userStopped))

        XCTAssertEqual(stopped.durationMs, 24_000)
        XCTAssertTrue(stopped.roomDiarize)
        XCTAssertEqual(stopped.platformValue, .omi)
        let audio = try controller.readAudio(meetingID: meeting.id, channel: .you)
        XCTAssertEqual(audio.count, 24_000 * 16, accuracy: 640)
        XCTAssertTrue(try controller.readAudio(meetingID: meeting.id, channel: .remote).isEmpty)
        XCTAssertTrue(try database.turns(meetingID: meeting.id).allSatisfy { $0.speakerName == "Speaker" })

        // Speakers are told apart, and the one who talks longest is not taken to be the user.
        let diarizer = FakeDiarizer(segments: [
            DiarizedSegment(clusterID: "a", startMs: 0, endMs: 20_000, embedding: [1, 0]),
            DiarizedSegment(clusterID: "b", startMs: 20_000, endMs: 24_000, embedding: [0, 1])
        ])
        let post = PostMeetingDiarizer(database: database, diarizer: diarizer, transcriber: WindowTranscriber())
        let processed = await post.processMeeting(meetingID: meeting.id, remoteSamples: [], youSamples: audio)
        XCTAssertTrue(processed)
        let again = await post.applyRoomDiarization(meetingID: meeting.id, micSamples: audio)
        XCTAssertFalse(again)
        XCTAssertEqual(try database.turns(meetingID: meeting.id).map(\.speakerName), ["Speaker 1", "Speaker 2"])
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
