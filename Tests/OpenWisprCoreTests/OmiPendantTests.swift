import AVFoundation
import XCTest
import os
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
    /// A pendant that connects but never answers a read.
    var answers = true
    var packetID: UInt16 = 65_500
    var scanning = false
    /// The number of the connection asked for last.
    var connection = 0

    func scan() {
        scans += 1
        scanning = true
    }
    func stopScan() { scanning = false }
    func connect(to id: UUID, connection: Int) {
        holding = true
        connects.append(id)
        self.connection = connection
    }
    func disconnect() { holding = false }
    func read(_ characteristic: String) {
        reads.append(characteristic)
        guard answers else { return }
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
    func arrive() { onEvent?(.connected(connection: connection, name: "Omi 0000")) }
    /// The link goes, so nothing is held until it is asked for again.
    func drop() {
        holding = false
        onEvent?(.disconnected(connection: connection))
    }
    func send(_ data: Data, _ characteristic: String, connection: Int? = nil) {
        onEvent?(.value(connection: connection ?? self.connection, characteristic: characteristic, data: data))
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

/// The capture controller reads the clock on its audio queue while the test moves it.
private final class Time: Sendable {
    private let value = OSAllocatedUnfairLock<Int64>(initialState: 1_000_000)
    var now: Int64 {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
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
        pass(71, pendant)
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

    func testLostPacketsBecomeSilenceWhereTheyWere() throws {
        let tone = try opusFrames((0..<16_000).map { 0.3 * sin(Float($0) * 2 * .pi * 440 / 16_000) })
        let pendant = recording()
        for index in 0..<26 {
            time.now += 20
            transport.audio(tone[index], lost: (10..<15).contains(index))
        }
        XCTAssertEqual(samples.count, 25 * 320)
        XCTAssertTrue(samples[10 * 320..<15 * 320].allSatisfy { $0 == 0 })
        XCTAssertTrue(samples[9 * 320..<10 * 320].contains { $0 != 0 })
        XCTAssertTrue(samples[16 * 320..<17 * 320].contains { $0 != 0 })
        pendant.stopRecording()
    }

    func testLostTimeIsCountedInFramesAndCutFramesAreNotGivenOut() {
        var assembler = OmiFrameAssembler()
        func packet(_ id: UInt16, _ index: UInt8, _ bytes: [UInt8]) -> OmiFrameAssembler.Frame? {
            assembler.append(Data([UInt8(id & 0xff), UInt8(id >> 8), index] + bytes))
        }
        // Frames of three notifications.
        XCTAssertNil(packet(0, 0, [1, 1]))
        XCTAssertNil(packet(1, 1, [1, 1]))
        XCTAssertNil(packet(2, 2, [1]))
        XCTAssertEqual(packet(3, 0, [2, 2])?.missing, 0)
        XCTAssertEqual(assembler.flush(), nil, "the end of this one is not in yet")
        // One whole frame is lost: three numbers, one frame.
        XCTAssertNil(packet(6, 0, [3, 3]))
        XCTAssertNil(packet(7, 1, [3, 3]))
        XCTAssertNil(packet(8, 2, [3]))
        // The next one loses its end: nothing of it is given out.
        XCTAssertEqual(packet(9, 0, [4, 4]), .init(opus: Data([3, 3, 3, 3, 3]), missing: 1))
        XCTAssertNil(packet(10, 1, [4, 4]))
        XCTAssertNil(packet(12, 0, [5, 5]))
        XCTAssertNil(packet(13, 1, [5, 5]))
        XCTAssertNil(packet(14, 2, [5]))
        let after = assembler.flush()
        XCTAssertEqual(after?.opus, Data([5, 5, 5, 5, 5]))
        XCTAssertEqual(after?.missing, 1)
    }

    func testRepeatedAndLatePacketsAreIgnored() {
        var assembler = OmiFrameAssembler()
        func packet(_ id: UInt8) -> OmiFrameAssembler.Frame? { assembler.append(Data([id, 0, 0, id])) }
        XCTAssertNil(packet(100))
        XCTAssertEqual(packet(101), .init(opus: Data([100]), missing: 0))
        XCTAssertNil(packet(101))
        XCTAssertNil(packet(99))
        XCTAssertEqual(packet(102), .init(opus: Data([101]), missing: 0))
        XCTAssertEqual(packet(103), .init(opus: Data([102]), missing: 0))
    }

    func testAWildPacketNumberCannotClaimMoreTimeThanPassed() {
        let pendant = recording()
        stream(10)
        transport.packetID &+= 30_000
        stream(3)
        XCTAssertLessThan(samples.count, 13 * 320 + 17_000)
        pendant.stopRecording()
    }

    func testStoppingBeforeTheDropIsReportedKeepsTheTime() {
        let pendant = recording()
        stream(50)
        time.now += 5_000
        pendant.stopRecording()
        XCTAssertEqual(samples.count, 6_000 * 16, accuracy: 640)
    }

    func testOnlyDecodedAudioStartsTheMeeting() {
        let pendant = chosenPendant()
        var began = 0
        pendant.startRecording(begin: { began += 1; return { _ in } }, failed: { [unowned self] in failures.append($0) })
        transport.arrive()
        for _ in 0..<15 {
            for _ in 0..<50 { transport.audio(Data([0x03, 0x00])) }
            pass(1, pendant)
        }
        XCTAssertEqual(began, 0)
        XCTAssertEqual(failures, [.noAudio])
        XCTAssertFalse(transport.holding)
    }

    func testAnOlderConnectionIsIgnored() {
        let pendant = recording()
        stream(5)
        pendant.stopRecording()
        let old = transport.connection
        samples = []
        var began = 0
        pendant.startRecording(begin: { [unowned self] in began += 1; return { self.samples += $0 } }, failed: { _ in })
        transport.arrive()
        for id in UInt8(0)..<3 { transport.send(Data([id, 0, 0, 0xb8, 0, 0]), OmiProtocol.audioData, connection: old) }
        XCTAssertEqual(began, 0)
        transport.onEvent?(.disconnected(connection: old))
        XCTAssertEqual(pendant.state, .connected)
        pendant.stopRecording()
    }

    func testPairingGivesUpWithoutAnAnswer() {
        // Nothing heard, heard but never connected, and connected but mute.
        for step in 0..<3 {
            let pendant = makePendant()
            pendant.connect()
            transport.onEvent?(.bluetoothOn)
            if step > 0 { transport.advertise() }
            pass(3, pendant)
            if step == 2 {
                transport.answers = false
                transport.arrive()
            }
            pass(11, pendant)
            XCTAssertNotEqual(pendant.state, .noAnswer)
            pass(1, pendant)
            XCTAssertEqual(pendant.state, .noAnswer)
            XCTAssertFalse(transport.holding)
            XCTAssertFalse(transport.scanning)
            XCTAssertFalse(pendant.isRemembered)
        }
    }

    func testPairingWaitsForBluetooth() {
        let pendant = makePendant()
        pendant.connect()
        // macOS is asking the user for permission.
        pass(60, pendant)
        XCTAssertEqual(pendant.state, .searching)
        transport.onEvent?(.bluetoothOff)
        pass(60, pendant)
        XCTAssertEqual(pendant.state, .bluetoothOff)
        transport.onEvent?(.bluetoothOn)
        pass(14, pendant)
        XCTAssertEqual(pendant.state, .searching)
        pass(1, pendant)
        XCTAssertEqual(pendant.state, .noAnswer)
    }

    func testScansFiveSecondsInThirty() {
        let pendant = chosenPendant()
        XCTAssertTrue(transport.scanning)
        var listening = 0
        for _ in 0..<60 {
            pass(1, pendant)
            if transport.scanning { listening += 1 }
        }
        XCTAssertEqual(listening, 10)
    }

    /// Bluetooth can deliver what was said during a private dictation after the key is up.
    func testLatePendantAudioStaysPrivate() {
        let pendant = recording()
        stream(50)
        pendant.setPrivate(true)
        // Nothing arrives while the key is held, or for 3 seconds after.
        time.now += 2_000
        pendant.setPrivate(false)
        time.now += 3_000
        samples = []
        for _ in 0..<100 { transport.audio() }
        XCTAssertTrue(samples.allSatisfy { $0 == 0 })
        stream(200)
        XCTAssertTrue(samples.suffix(50 * 320).contains { $0 != 0 })
        pendant.stopRecording()
    }

    func testPrivateAudioIsMutedUntilTwoSecondsAfterTheKeyIsUp() {
        let pendant = recording()
        stream(50)
        pendant.setPrivate(true)
        samples = []
        stream(50)
        pendant.setPrivate(false)
        stream(95)
        XCTAssertTrue(samples.allSatisfy { $0 == 0 })
        stream(60)
        XCTAssertTrue(samples.suffix(30 * 320).contains { $0 != 0 })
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
        XCTAssertEqual(samples.count, 220 * 320)
    }

    func testFragmentedFramesAreJoined() {
        var assembler = OmiFrameAssembler()
        XCTAssertNil(assembler.append(Data([0, 0, 0, 1, 2])))
        XCTAssertNil(assembler.append(Data([1, 0, 1, 3])))
        XCTAssertEqual(assembler.append(Data([2, 0, 0, 4])), .init(opus: Data([1, 2, 3]), missing: 0))
        XCTAssertNil(assembler.append(Data([2, 0, 0, 5])))
        let pendant = recording()
        stream(20, pieces: 3)
        XCTAssertEqual(samples.count, 19 * 320)
        XCTAssertTrue(samples.contains { $0 != 0 })
        pendant.stopRecording()
    }

    func testDisconnectionAndReturnKeepTheTime() {
        let pendant = recording()
        stream(50)
        transport.drop()
        pass(15, pendant)
        XCTAssertEqual(pendant.state, .lost)
        XCTAssertTrue(pendant.audioSilent)
        XCTAssertEqual(transport.connects.count, 3, "set up, recording, and again after the drop")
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
        let drafts = try database.turns(meetingID: stopped.id)
        XCTAssertFalse(drafts.isEmpty)
        XCTAssertTrue(drafts.allSatisfy { $0.speakerName == "Speaker" })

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

    /// The app's own meeting paths, without launching it.
    private func app(_ pendant: OmiPendant) throws -> (AppDelegate, MeetingCaptureController, DatabaseManager) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("openwispr-omi-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let database = try DatabaseManager(url: root.appendingPathComponent("openwispr.sqlite"))
        let time = time
        let delegate = AppDelegate()
        delegate.model = AppModel(database: database, pendant: pendant)
        delegate.meetingCapture = MeetingCaptureController(database: database, dataRoot: root, clock: { time.now })
        delegate.meetingDetector = MeetingDetector(database: nil, scanner: { [] })
        return (delegate, delegate.meetingCapture, database)
    }

    /// A meeting the Mac's sleep stopped, with its banner.
    private func interrupted(_ platform: MeetingPlatform, _ delegate: AppDelegate, _ database: DatabaseManager) throws -> String {
        let meeting = try delegate.meetingCapture.startMeeting(platform: platform, title: "Meeting")
        delegate.meetingCapture.handleWillSleep()
        delegate.model.recoveryBanners = LaunchRecovery.banners(
            tcc: SystemPermissionsService().currentStatus(), orphanedMeetings: try database.orphanedMeetings()
        )
        return meeting.id
    }

    func testDeletingTheMeetingBeingRecordedStopsTheCapture() throws {
        let pendant = chosenPendant()
        let (delegate, controller, _) = try app(pendant)
        delegate.makeActions().startOmiRecording()
        transport.arrive()
        stream(5)
        delegate.makeActions().deleteMeeting(try XCTUnwrap(controller.activeMeetingID))
        XCTAssertFalse(controller.isRecording)
        XCTAssertFalse(pendant.isRecording)
        XCTAssertFalse(transport.holding)

        let manual = try controller.startMeeting(platform: .manual, title: "Meeting")
        delegate.makeActions().deleteMeeting(manual.id)
        XCTAssertFalse(controller.isRecording)
    }

    func testResumingAnOmiMeetingWaitsForAudio() throws {
        let pendant = chosenPendant()
        let (delegate, controller, database) = try app(pendant)
        let id = try interrupted(.omi, delegate, database)

        delegate.handleRecovery(.resumeMeeting(id))
        XCTAssertTrue(pendant.isStarting)
        XCTAssertFalse(controller.isRecording)
        pass(15, pendant)
        XCTAssertFalse(controller.isRecording)
        XCTAssertEqual(delegate.model.recoveryBanners.count, 1, "it can be resumed again")

        delegate.handleRecovery(.resumeMeeting(id))
        transport.arrive()
        stream(3)
        XCTAssertEqual(controller.activeMeetingID, id)
        XCTAssertTrue(controller.isRecording)
        pendant.stopRecording()
    }

    func testResumingWithoutAPendantSaysSo() throws {
        let pendant = makePendant()
        let (delegate, controller, database) = try app(pendant)
        let id = try interrupted(.omi, delegate, database)
        delegate.handleRecovery(.resumeMeeting(id))
        XCTAssertFalse(controller.isRecording)
        XCTAssertEqual(delegate.model.meetingAlert, "Connect your Omi pendant in Settings first.")
    }

    func testNothingElseRecordsWhileThePendantConnects() throws {
        let pendant = chosenPendant()
        let (delegate, controller, database) = try app(pendant)
        let id = try interrupted(.manual, delegate, database)
        delegate.makeActions().startOmiRecording()
        delegate.handleRecovery(.resumeMeeting(id))
        delegate.makeActions().startRecording()
        XCTAssertFalse(controller.isRecording)

        // A failure of the pendant leaves other recordings alone.
        pendant.stopRecording()
        _ = try controller.startMeeting(platform: .manual, title: "Meeting")
        delegate.pendantFailed(.noAudio)
        XCTAssertTrue(controller.isRecording)
        delegate.makeActions().startOmiRecording()
        XCTAssertFalse(pendant.isRecording)
    }

    func testACallSeenWhileThePendantRecordsNeverStopsIt() throws {
        let pendant = chosenPendant()
        let (delegate, _, _) = try app(pendant)
        let detector = try XCTUnwrap(delegate.meetingDetector)
        delegate.makeActions().startOmiRecording()

        let call = [AudioProcessSnapshot(pid: 42, bundleID: "us.zoom.xos", name: "zoom.us", isRunningInput: true)]
        var stops = 0
        detector.onAutoStopRequested = { stops += 1 }
        var asked = 0
        detector.onStartRequested = { candidate, _ in
            asked += 1
            delegate.startAutoDetectedMeeting(candidate: candidate)
        }
        _ = detector.ingestForTesting(processes: call, atMs: 0, instantAutoStart: true)
        _ = detector.ingestForTesting(processes: call, atMs: 3_000, instantAutoStart: true)
        _ = detector.ingestForTesting(processes: [], atMs: 4_000)
        _ = detector.ingestForTesting(processes: [], atMs: 60_000)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(stops, 0)
        pendant.stopRecording()
    }

    func testAppleDecodesAnOpusFrame() throws {
        let decoder = try XCTUnwrap(OmiOpusDecoder())
        let frames = try opusFrames((0..<16_000).map { 0.3 * sin(Float($0) * 2 * .pi * 440 / 16_000) })
        let decoded = frames.flatMap { decoder.decode($0) ?? [] }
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

    func testALostFirstPieceDoesNotCostTheFrameBefore() {
        var assembler = OmiFrameAssembler()
        XCTAssertNil(assembler.append(Data([0, 0, 0, 1, 1])))
        XCTAssertNil(assembler.append(Data([1, 0, 1, 2])))
        // Packet 2, the first piece of the next frame, is lost.
        XCTAssertEqual(assembler.append(Data([3, 0, 1, 3])), .init(opus: Data([1, 1, 2]), missing: 0))
        XCTAssertNil(assembler.flush())
    }

    func testABluetoothResetKeepsTheTime() {
        let pendant = recording()
        stream(50)
        // The link dies with no disconnection reported, then Bluetooth comes back.
        pass(10, pendant)
        transport.onEvent?(.bluetoothOn)
        transport.arrive()
        stream(50)
        pendant.stopRecording()
        XCTAssertEqual(samples.count, 12_000 * 16, accuracy: 1280)
    }

    func testFramesThatDoNotDecodeAreCountedOnce() {
        let pendant = recording()
        stream(50)
        for _ in 0..<250 {
            time.now += 20
            transport.audio(Data([0x03, 0x00]))
        }
        pendant.stopRecording()
        XCTAssertEqual(samples.count, 6_000 * 16, accuracy: 640)
    }
}
