import SwiftUI
import XCTest
import os
@testable import OpenWisprCore
@testable import OpenWisprKit

// MARK: - Fakes

final class FakePermissions: PermissionsProviding, @unchecked Sendable {
    var status: TCCPreflightResult
    var grantOnRequest: Bool
    private(set) var openedSettings: [PermissionKind] = []

    init(status: TCCPreflightResult, grantOnRequest: Bool = true) {
        self.status = status
        self.grantOnRequest = grantOnRequest
    }

    func currentStatus() -> TCCPreflightResult { status }

    func requestMicrophone() async -> Bool {
        if grantOnRequest { status.microphone = .granted }
        return grantOnRequest
    }

    func requestInputMonitoring() -> Bool {
        if grantOnRequest { status.inputMonitoring = .granted }
        return grantOnRequest
    }

    func requestAccessibility(prompt: Bool) -> Bool {
        if grantOnRequest { status.accessibility = .granted }
        return grantOnRequest
    }

    func requestCalendar() async -> Bool {
        if grantOnRequest { status.calendar = .granted }
        return grantOnRequest
    }

    func openSystemSettings(for kind: PermissionKind) {
        openedSettings.append(kind)
    }
}

struct FakeDiskSpace: DiskSpaceProviding {
    let bytes: Int64
    func availableBytes(at url: URL) -> Int64 { bytes }
}

final class FakeTransport: ModelFileTransport, @unchecked Sendable {
    struct State {
        var requestedURLs: [String] = []
        var resumeOffsets: [String: Int64] = [:]
    }

    var payloads: [String: Data]
    private let state = OSAllocatedUnfairLock<State>(initialState: State())

    var requestedURLs: [String] { state.withLock { $0.requestedURLs } }
    var resumeOffsets: [String: Int64] { state.withLock { $0.resumeOffsets } }

    init(payloads: [String: Data]) {
        self.payloads = payloads
    }

    func download(
        from url: URL,
        to partialURL: URL,
        resumeOffset: Int64,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let key = url.absoluteString
        state.withLock { state in
            state.requestedURLs.append(key)
            state.resumeOffsets[key] = resumeOffset
        }

        guard let data = payloads[key] else {
            throw ModelDownloadError.downloadFailed(file: partialURL.lastPathComponent, reason: "404 in fake transport")
        }
        try FileManager.default.createDirectory(at: partialURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        onProgress(resumeOffset)

        let start = min(Int(resumeOffset), data.count)
        let remaining = data.subdata(in: start..<data.count)
        if FileManager.default.fileExists(atPath: partialURL.path) {
            let handle = try FileHandle(forWritingTo: partialURL)
            try handle.seekToEnd()
            try handle.write(contentsOf: remaining)
            try handle.close()
        } else {
            try remaining.write(to: partialURL)
        }
        onProgress(Int64(data.count))
    }
}

final class FakeLaunchAtLogin: LaunchAtLoginControlling, @unchecked Sendable {
    var isEnabled: Bool
    var failSet = false

    init(isEnabled: Bool = false) {
        self.isEnabled = isEnabled
    }

    func setEnabled(_ enabled: Bool) throws {
        if failSet { throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "SMAppService failed"]) }
        isEnabled = enabled
    }
}

struct FakeTapVerifier: SystemAudioTapVerifying {
    let result: TapVerificationResult
    func verifySystemAudioTap(timeoutMs: Int) async -> TapVerificationResult { result }
}

// MARK: - Tests

final class OnboardingAndRecoveryTests: XCTestCase {
    private var tempDirectories: [URL] = []
    private var defaultsSuites: [String] = []

    override func tearDown() {
        super.tearDown()
        for url in tempDirectories { try? FileManager.default.removeItem(at: url) }
        tempDirectories.removeAll()
        for suite in defaultsSuites { UserDefaults().removePersistentDomain(forName: suite) }
        defaultsSuites.removeAll()
    }

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("openwispr-onboarding-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        tempDirectories.append(url)
        return url
    }

    private func makeStateStore() -> OnboardingStateStore {
        let suite = "openwispr-onboarding-tests-\(UUID().uuidString)"
        defaultsSuites.append(suite)
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return OnboardingStateStore(defaults: defaults)
    }

    private struct Fixture {
        let manifest: ModelManifest
        let payloads: [String: Data]
        let lightModelID: String
        let fullModelID: String
    }

    private func makeFixture(corruptFull: Bool = false) -> Fixture {
        let lightID = "parakeet-mini"
        let fullID = "qwen-mini"
        let lightFiles: [(String, Data)] = [
            ("Encoder.mlmodelc/weights/weight.bin", Data(repeating: 0x11, count: 2048)),
            ("parakeet_vocab.json", Data("{\"vocab\":true}".utf8))
        ]
        let fullFiles: [(String, Data)] = [
            ("config.json", Data("{\"model\":\"qwen\"}".utf8)),
            ("model.safetensors", Data(repeating: 0x22, count: 4096))
        ]

        func makeModel(id: String, bundle: String, files: [(String, Data)], corrupt: Bool) -> (ModelSpec, [String: Data]) {
            let specs = files.map { path, data -> ModelFileSpec in
                let digestSource = corrupt ? Data(repeating: 0x99, count: data.count) : data
                return ModelFileSpec(path: path, size: Int64(data.count), sha256: ModelDownloader.sha256Hex(of: digestSource))
            }
            let model = ModelSpec(
                id: id,
                displayName: id,
                bundle: bundle,
                repo: "openwispr/\(id)",
                revision: String(repeating: "a", count: 40),
                destination: "models/\(id)",
                totalBytes: specs.reduce(0) { $0 + ($1.size ?? 0) },
                files: specs
            )
            var payloads: [String: Data] = [:]
            for (path, data) in files {
                payloads[URL(string: "https://example.test/\(id)/\(path)")!.absoluteString] = data
            }
            return (model, payloads)
        }

        let (light, lightPayloads) = makeModel(id: lightID, bundle: "light", files: lightFiles, corrupt: false)
        let (full, fullPayloads) = makeModel(id: fullID, bundle: "full", files: fullFiles, corrupt: corruptFull)
        let manifest = ModelManifest(manifestVersion: 1, models: [light, full])
        return Fixture(
            manifest: manifest,
            payloads: lightPayloads.merging(fullPayloads) { a, _ in a },
            lightModelID: lightID,
            fullModelID: fullID
        )
    }

    private func makeDownloader(fixture: Fixture, dataRoot: URL, diskBytes: Int64 = 20_000_000_000, transport: FakeTransport? = nil) -> (ModelDownloader, FakeTransport) {
        let fakeTransport = transport ?? FakeTransport(payloads: fixture.payloads)
        let downloader = ModelDownloader(
            manifest: fixture.manifest,
            dataRoot: dataRoot,
            diskGuard: DiskSpaceGuard(provider: FakeDiskSpace(bytes: diskBytes)),
            transport: fakeTransport,
            urlBuilder: { model, file in
                URL(string: "https://example.test/\(model.id)/\(file.path)")!
            }
        )
        return (downloader, fakeTransport)
    }

    // MARK: - Disk space guard

    func testDiskSpaceGuardThresholds() {
        let dest = URL(fileURLWithPath: "/tmp/openwispr-unused")
        let exactly8 = DiskSpaceGuard(provider: FakeDiskSpace(bytes: 8_000_000_000)).evaluate(tier: .full, destination: dest)
        XCTAssertTrue(exactly8.isSufficient)
        let below8 = DiskSpaceGuard(provider: FakeDiskSpace(bytes: 7_999_999_999)).evaluate(tier: .full, destination: dest)
        XCTAssertFalse(below8.isSufficient)
        XCTAssertTrue(below8.message.contains("8 GB") || below8.message.contains("Choose Light"))
        let exactly3 = DiskSpaceGuard(provider: FakeDiskSpace(bytes: 3_000_000_000)).evaluate(tier: .light, destination: dest)
        XCTAssertTrue(exactly3.isSufficient)
        let below3 = DiskSpaceGuard(provider: FakeDiskSpace(bytes: 2_900_000_000)).evaluate(tier: .light, destination: dest)
        XCTAssertFalse(below3.isSufficient)

        XCTAssertThrowsError(try DiskSpaceGuard(provider: FakeDiskSpace(bytes: 1_000)).ensureSpace(tier: .full, destination: dest)) { error in
            guard case let DiskSpaceError.insufficientSpace(tier, _, required) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(tier, .full)
            XCTAssertEqual(required, 8_000_000_000)
        }
    }

    @MainActor
    func testFullBundleBlockedBelow8GBLeavesZeroTempFilesAndOffersLight() async throws {
        let dataRoot = try makeTempDirectory()
        let fixture = makeFixture()
        let (downloader, transport) = makeDownloader(fixture: fixture, dataRoot: dataRoot, diskBytes: 5_000_000_000)
        let permissions = FakePermissions(status: TCCPreflightResult(microphone: .granted, inputMonitoring: .granted, accessibility: .granted))
        let model = OnboardingFlowModel(
            manifest: fixture.manifest,
            permissions: permissions,
            diskSpaceProvider: FakeDiskSpace(bytes: 5_000_000_000),
            downloader: downloader,
            launchAtLogin: FakeLaunchAtLogin(),
            tapVerifier: FakeTapVerifier(result: .success(peakMagnitude: 0.2)),
            stateStore: makeStateStore(),
            dataRoot: dataRoot
        )

        model.selectTier(.full)
        XCTAssertEqual(model.diskStatus?.isSufficient, false)
        await model.performDownload()

        XCTAssertNotNil(model.diskError)
        XCTAssertTrue(model.diskError?.contains("Not enough free disk space") == true)
        XCTAssertEqual(model.downloadPhase, .idle)
        XCTAssertTrue(transport.requestedURLs.isEmpty, "No download may start when disk space is insufficient")
        let modelsDir = dataRoot.appendingPathComponent("models")
        XCTAssertFalse(FileManager.default.fileExists(atPath: modelsDir.appendingPathComponent(".tmp").path), "Zero partial temp files allowed")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dataRoot.path).isEmpty)

        // Light install is allowed at 5 GB and auto-enables Raw ASR only.
        model.selectTier(.light)
        XCTAssertTrue(model.rawASRRecommended)
        XCTAssertEqual(model.diskStatus?.isSufficient, true)
        XCTAssertNil(model.diskError)
        await model.performDownload()
        XCTAssertEqual(model.downloadPhase, .complete)
        XCTAssertTrue(model.canFinish)
        model.selectTier(.full)
        XCTAssertEqual(model.downloadPhase, .idle, "Choosing Full after Light must offer the Full download")
        model.selectTier(.light)
        XCTAssertEqual(model.downloadPhase, .complete)
        XCTAssertFalse(transport.requestedURLs.isEmpty)
        let installedLight = downloader.isModelInstalled(fixture.manifest.model(id: fixture.lightModelID)!)
        XCTAssertTrue(installedLight)
        let installedFull = downloader.isModelInstalled(fixture.manifest.model(id: fixture.fullModelID)!)
        XCTAssertFalse(installedFull)
        XCTAssertFalse(FileManager.default.fileExists(atPath: downloader.tempDirectory.path))
    }

    // MARK: - Downloader

    func testSHA256MismatchCleansUpPartialsAndFinalFiles() async throws {
        let dataRoot = try makeTempDirectory()
        let fixture = makeFixture(corruptFull: true)
        let (downloader, _) = makeDownloader(fixture: fixture, dataRoot: dataRoot)
        do {
            _ = try await downloader.download(tier: .full)
            XCTFail("Expected checksumMismatch")
        } catch let error as ModelDownloadError {
            guard case let .checksumMismatch(file, expected, actual) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertFalse(file.isEmpty)
            XCTAssertEqual(expected.count, 64)
            XCTAssertEqual(actual.count, 64)
            XCTAssertNotEqual(expected, actual)
        }
        // `.tmp` (partials) must be purged; the corrupted model must have no installed files.
        XCTAssertFalse(FileManager.default.fileExists(atPath: downloader.tempDirectory.path), "Temp partials must be purged after checksum failure")
        let corruptModel = try XCTUnwrap(fixture.manifest.model(id: fixture.fullModelID))
        XCTAssertFalse(FileManager.default.fileExists(atPath: downloader.destinationDirectory(for: corruptModel).appendingPathComponent("model.safetensors").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: downloader.destinationDirectory(for: corruptModel).appendingPathComponent("config.json").path))
    }

    func testResumableDownloadSkipsInstalledAndResumesFromPartial() async throws {
        let dataRoot = try makeTempDirectory()
        let fixture = makeFixture()
        let (downloader, transport) = makeDownloader(fixture: fixture, dataRoot: dataRoot)
        let modelID = fixture.lightModelID
        let model = try XCTUnwrap(fixture.manifest.model(id: modelID))
        let firstFile = model.files[0]
        let secondFile = model.files[1]

        // Pre-install the first file with correct content -> must be skipped.
        let firstFinal = downloader.destinationURL(for: model, file: firstFile)
        try FileManager.default.createDirectory(at: firstFinal.deletingLastPathComponent(), withIntermediateDirectories: true)
        let firstData = try XCTUnwrap(fixture.payloads["https://example.test/\(modelID)/\(firstFile.path)"])
        try firstData.write(to: firstFinal)

        // Pre-seed a partial second file with its first half -> transport must resume.
        let secondPayload = try XCTUnwrap(fixture.payloads["https://example.test/\(modelID)/\(secondFile.path)"])
        let half = secondPayload.count / 2
        let partial = downloader.partialURL(for: model, file: secondFile)
        try FileManager.default.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        try secondPayload.subdata(in: 0..<half).write(to: partial)

        try await downloader.download(model: model)

        XCTAssertFalse(transport.requestedURLs.contains("https://example.test/\(modelID)/\(firstFile.path)"), "Installed file must be skipped")
        let secondURL = "https://example.test/\(modelID)/\(secondFile.path)"
        XCTAssertEqual(transport.resumeOffsets[secondURL], Int64(half), "Partial download must resume from existing bytes")
        XCTAssertTrue(downloader.isModelInstalled(model))
        XCTAssertEqual(try Data(contentsOf: downloader.destinationURL(for: model, file: secondFile)), secondPayload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))

        // Second run skips everything: no additional transport requests.
        let requestCount = transport.requestedURLs.count
        try await downloader.download(model: model)
        XCTAssertEqual(transport.requestedURLs.count, requestCount)
    }

    // MARK: - Verification chime / silent zero

    func testVerificationChimeDetectsSilentZeroBuffer() {
        let chime = VerificationChime.generatePCM()
        XCTAssertEqual(chime.count, Int(VerificationChime.defaultSampleRate * 0.25), accuracy: 2)
        let analysis = VerificationChime.analyze(chime)
        XCTAssertFalse(analysis.isSilent)
        XCTAssertGreaterThan(analysis.peakMagnitude, 0.15)
        XCTAssertLessThanOrEqual(analysis.peakMagnitude, 0.3)

        let silence = [Float](repeating: 0, count: 12_000)
        let silentAnalysis = VerificationChime.analyze(silence)
        XCTAssertTrue(silentAnalysis.isSilent)
        XCTAssertEqual(silentAnalysis.peakMagnitude, 0)
        XCTAssertTrue(VerificationChime.analyze([]).isSilent)

        XCTAssertEqual(TapVerificationResult.evaluate(samples: silence), .silentZero)
        let result = TapVerificationResult.evaluate(samples: chime)
        XCTAssertTrue(result.isSuccess)
        if case let .success(peak) = result {
            XCTAssertEqual(peak, analysis.peakMagnitude, accuracy: 0.0001)
        } else {
            XCTFail("Expected success")
        }
    }

    // MARK: - Bundled manifest

    func testBundledManifestPinsRealRevisionsAndChecksums() throws {
        let manifest = try ModelManifest.loadBundled()
        XCTAssertEqual(manifest.models.count, 3)
        XCTAssertEqual(Set(manifest.models.map(\.id)), [
            "parakeet-tdt-0.6b-v3-coreml",
            "speaker-diarization-coreml",
            "qwen3-4b-4bit"
        ])
        for model in manifest.models {
            XCTAssertTrue(model.isPinned, "\(model.id) must pin a 40-char revision and 64-hex SHA-256 per file")
            XCTAssertEqual(model.revision.count, 40)
            XCTAssertFalse(model.files.isEmpty)
            for file in model.files {
                XCTAssertTrue(file.hasValidSHA256, "Invalid sha256 for \(model.id)/\(file.path)")
            }
        }
        let light = manifest.models(for: .light)
        XCTAssertEqual(light.map(\.id), ["parakeet-tdt-0.6b-v3-coreml"])
        let full = manifest.models(for: .full)
        XCTAssertEqual(full.count, 3)
        XCTAssertGreaterThan(manifest.totalDownloadBytes(for: .full), manifest.totalDownloadBytes(for: .light))

        // FluidAudio requires these CoreML bundles to exist locally.
        let parakeet = try XCTUnwrap(manifest.model(id: "parakeet-tdt-0.6b-v3-coreml"))
        let tops = Set(parakeet.files.map { $0.path.split(separator: "/").first.map(String.init) ?? "" })
        XCTAssertTrue(tops.isSuperset(of: ["Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecision.mlmodelc"]))
    }

    // MARK: - Launch preflight banners

    func testHealthyTCCAndNoOrphansProducesNoBanners() {
        let healthy = TCCPreflightResult(microphone: .granted, inputMonitoring: .granted, accessibility: .granted, systemAudio: .notDetermined, calendar: .notDetermined)
        XCTAssertTrue(healthy.isHealthy)
        XCTAssertTrue(LaunchRecovery.banners(tcc: healthy, orphanedMeetings: []).isEmpty)
    }

    func testBrokenTCCBannerNamesOnlyAffectedPermissionsWithTCCUtilHint() {
        let tcc = TCCPreflightResult(microphone: .granted, inputMonitoring: .denied, accessibility: .denied)
        XCTAssertFalse(tcc.isHealthy)
        XCTAssertEqual(tcc.brokenPermissions, [.inputMonitoring, .accessibility])

        let banners = LaunchRecovery.banners(tcc: tcc, orphanedMeetings: [])
        XCTAssertEqual(banners.count, 1)
        let banner = banners[0]
        XCTAssertEqual(banner.kind, .tccReset)
        XCTAssertTrue(banner.message.contains("Input Monitoring"))
        XCTAssertTrue(banner.message.contains(ControlPermission.settingsName))
        XCTAssertFalse(banner.message.contains("Microphone"))
        XCTAssertEqual(banner.tccutilHint, "tccutil reset ListenEvent com.openwispr.app && tccutil reset Accessibility com.openwispr.app")
        XCTAssertTrue(banner.actions.contains { $0.action == .reverifyPermissions })
        XCTAssertTrue(banner.actions.contains { $0.action == .copyTCCResetHint })
        XCTAssertTrue(banner.actions.contains { $0.action == .openSettings(.inputMonitoring) })
        XCTAssertFalse(banner.actions.contains { $0.action == .openSettings(.microphone) })
    }

    func testOrphanedMeetingBannerShowsActions() {
        let now: Int64 = 1_700_000_000_000
        let started = now - 42 * 60 * 1000
        let meeting = Meeting(id: "m-orphan", title: "Design review", platform: .zoom, startedAt: started, status: .recording)
        let healthy = TCCPreflightResult(microphone: .granted, inputMonitoring: .granted, accessibility: .granted)
        let banners = LaunchRecovery.banners(tcc: healthy, orphanedMeetings: [meeting])
        XCTAssertEqual(banners.count, 1)
        let banner = banners[0]
        XCTAssertEqual(banner.kind, .orphanedMeeting)
        XCTAssertEqual(banner.title, "Meeting interrupted")
        XCTAssertEqual(banner.actions.map(\.title), ["Finish & Transcribe", "Discard"])
        XCTAssertEqual(banner.actions.map(\.action), [.finalizeMeeting("m-orphan"), .discardMeeting("m-orphan")])
        XCTAssertNil(banner.tccutilHint)

        // Both TCC and orphan banners appear together when both trigger.
        let broken = TCCPreflightResult(microphone: .denied, inputMonitoring: .granted, accessibility: .granted)
        let both = LaunchRecovery.banners(tcc: broken, orphanedMeetings: [meeting])
        XCTAssertEqual(both.map(\.kind), [.tccReset, .orphanedMeeting])
        XCTAssertTrue(both[0].message.contains("Microphone"))
        XCTAssertFalse(both[0].message.contains(ControlPermission.settingsName))
        XCTAssertEqual(both[0].tccutilHint, "tccutil reset Microphone com.openwispr.app")
    }

    @MainActor
    func testAFailedMeetingDeleteKeepsItsBannerAndSaysSo() throws {
        let database = try DatabaseManager(url: makeTempDirectory().appendingPathComponent("openwispr.sqlite"))
        let meeting = try database.insertMeeting(Meeting(id: "m-1", title: "Crash call", platform: .zoom, startedAt: 1, status: .interrupted))
        let model = AppModel(database: database)
        model.recoveryBanners = LaunchRecovery.banners(
            tcc: TCCPreflightResult(microphone: .granted, inputMonitoring: .granted, accessibility: .granted), orphanedMeetings: [meeting]
        )
        XCTAssertEqual(model.recoveryBanners.map(\.id), ["orphan-m-1"])
        try database.close() // Every write fails from here on.
        model.deleteMeeting(id: "m-1")
        XCTAssertEqual(model.recoveryBanners.map(\.id), ["orphan-m-1"])
        XCTAssertEqual(model.flowBarState, .error("Couldn't delete that meeting"))
    }

    @MainActor
    func testSpeakersCannotBeNamedWhileTheTranscriptIsBeingFinished() throws {
        let database = try DatabaseManager(url: makeTempDirectory().appendingPathComponent("openwispr.sqlite"))
        let delegate = AppDelegate()
        delegate.model = AppModel(database: database)
        delegate.model.finishingMeetingIDs = ["m"]
        delegate.makeActions().applySpeakerRename("m", "Remote", "Alice", false)
        XCTAssertEqual(delegate.model.flowBarState, .toast("You can name speakers when the transcript is finished"))
    }

    @MainActor
    func testALongTranscriptOpensQuickly() throws {
        struct Pane: View {
            let model: AppModel, meeting: Meeting, highlighted: String?
            @State var tab = MeetingDetailTab.transcript
            var body: some View {
                MeetingDetailPane(meetingID: meeting.id, initialMeeting: meeting, model: model, actions: AppActions(), highlightedTurnID: highlighted, tab: $tab)
                    .environmentObject(LandscapeState())
            }
        }
        let database = try DatabaseManager(url: makeTempDirectory().appendingPathComponent("openwispr.sqlite"))
        let meeting = try database.insertMeeting(Meeting(id: "m", title: "Planning", platform: .zoom, startedAt: 0, endedAt: 8_000_000, status: .completed))
        try database.replaceTurns(meetingID: "m", with: (0..<2000).map {
            Turn(id: "t\($0)", meetingID: "m", channel: .you, speakerName: "You", startMs: Int64($0) * 4000, endMs: Int64($0) * 4000 + 3500,
                 text: "We should send the budget draft to the team before the review on Friday.")
        })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let start = ProcessInfo.processInfo.systemUptime
        window.contentView = NSHostingView(rootView: Pane(model: AppModel(database: database), meeting: meeting, highlighted: nil))
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 3, "It took over 6 s with every row built at once")

        // A search hit far down is still scrolled to, though its row did not exist yet.
        window.contentView = NSHostingView(rootView: Pane(model: AppModel(database: database), meeting: meeting, highlighted: "t1500"))
        window.contentView?.layoutSubtreeIfNeeded()
        func scrollViews(in view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
        }
        var middle: CGFloat = 0
        let shown = ProcessInfo.processInfo.systemUptime
        // A busy test machine needs more than a moment for the animation.
        while abs(middle - 0.75) > 0.1, ProcessInfo.processInfo.systemUptime - shown < 15 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            let scroll = try XCTUnwrap(window.contentView.flatMap { scrollViews(in: $0).max { $0.frame.height < $1.frame.height } })
            middle = scroll.contentView.bounds.midY / (try XCTUnwrap(scroll.documentView?.frame.height))
        }
        print("scrolled to \(middle) after \(ProcessInfo.processInfo.systemUptime - shown) s")
        XCTAssertEqual(middle, 0.75, accuracy: 0.1)
    }

    /// Wrapping banner text once made the content taller than the window, which
    /// pushed the sidebar and meeting list out of sight and left the window blank.
    @MainActor
    func testRecoveryBannersKeepTheMainWindowContentInView() throws {
        let database = try DatabaseManager(url: makeTempDirectory().appendingPathComponent("openwispr.sqlite"))
        let now = EpochClock.nowMs()
        _ = try database.insertMeeting(Meeting(id: "m-1", title: "Weekly sync", platform: .zoom, startedAt: now, status: .completed))
        let model = AppModel(database: database)
        model.meetings = try database.allMeetings()
        model.recoveryBanners = LaunchRecovery.banners(
            tcc: TCCPreflightResult(microphone: .denied, inputMonitoring: .granted, accessibility: .denied),
            orphanedMeetings: [Meeting(id: "m-2", title: "Design review", platform: .zoom, startedAt: now, status: .recording)]
        )
        let size = NSSize(width: 1120, height: 720)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: MainWindowView(model: model, actions: AppActions()))
        window.contentView = host
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))

        func scrollViews(in view: NSView) -> [NSView] { (view is NSScrollView ? [view] : []) + view.subviews.flatMap(scrollViews) }
        let frames = scrollViews(in: host).map { $0.convert($0.bounds, to: nil) }
        XCTAssertGreaterThanOrEqual(frames.count, 2, "The meeting list and the open meeting")
        for frame in frames {
            XCTAssertGreaterThanOrEqual(frame.minY, 0)
            XCTAssertLessThanOrEqual(frame.maxY, size.height)
        }
    }

    @MainActor
    func testGrantButtonsOpenSystemSettingsWhenPermissionNotGranted() async throws {
        let permissions = FakePermissions(
            status: TCCPreflightResult(microphone: .notDetermined, inputMonitoring: .denied, accessibility: .denied),
            grantOnRequest: false
        )
        let model = OnboardingFlowModel(
            manifest: makeFixture().manifest,
            permissions: permissions,
            diskSpaceProvider: FakeDiskSpace(bytes: 20_000_000_000),
            downloader: nil,
            launchAtLogin: FakeLaunchAtLogin(),
            tapVerifier: FakeTapVerifier(result: .success(peakMagnitude: 0.2)),
            stateStore: makeStateStore(),
            dataRoot: try makeTempDirectory()
        )

        await model.requestPermission(.inputMonitoring)
        await model.requestPermission(.accessibility)
        await model.requestPermission(.microphone)

        XCTAssertEqual(permissions.openedSettings, [.inputMonitoring, .accessibility, .microphone],
                       "Grant buttons must open the exact System Settings panes when access is not yet granted")
    }

    @MainActor
    func testAltGrWarningCoversPrimaryAndSecondaryKeys() throws {
        let model = OnboardingFlowModel(
            manifest: makeFixture().manifest,
            permissions: FakePermissions(status: TCCPreflightResult()),
            diskSpaceProvider: FakeDiskSpace(bytes: 20_000_000_000),
            downloader: nil,
            launchAtLogin: FakeLaunchAtLogin(),
            tapVerifier: FakeTapVerifier(result: .success(peakMagnitude: 0.2)),
            stateStore: makeStateStore(),
            dataRoot: try makeTempDirectory()
        )
        model.primaryPTTKey = .fn
        model.externalKeyboardFallback = .rightCommand
        XCTAssertFalse(model.isAltGrWarningVisible)
        model.primaryPTTKey = .rightOption
        XCTAssertTrue(model.isAltGrWarningVisible, "Choosing Right Option as primary must show the ISO AltGr warning")
        model.primaryPTTKey = .fn
        model.externalKeyboardFallback = .rightOption
        XCTAssertTrue(model.isAltGrWarningVisible)
        model.externalKeyboardFallback = .f13
        XCTAssertFalse(model.isAltGrWarningVisible)
    }

    func testManifestLoaderHandlesXcodeBundleLayout() throws {
        // xcodebuild resource bundles use macOS layout: *.bundle/Contents/Resources/*.
        let root = try makeTempDirectory()
        let bundleURL = root.appendingPathComponent("OpenWispr_OpenWisprKit.bundle", isDirectory: true)
        let resources = bundleURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let source = repoRootForTests()
            .appendingPathComponent("Sources/OpenWisprKit/Resources/model-manifest.json")
        try FileManager.default.copyItem(at: source, to: resources.appendingPathComponent("model-manifest.json"))
        let located = ModelManifest.locateManifest(in: [bundleURL])
        XCTAssertEqual(located?.lastPathComponent, "model-manifest.json")
        let manifest = try ModelManifest.load(from: try XCTUnwrap(located))
        XCTAssertEqual(manifest.models.count, 3)

        // Flat SwiftPM layout also works.
        let flatRoot = try makeTempDirectory()
        let flatBundle = flatRoot.appendingPathComponent("OpenWispr_OpenWisprKit.bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: flatBundle, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: flatBundle.appendingPathComponent("model-manifest.json"))
        XCTAssertNotNil(ModelManifest.locateManifest(in: [flatBundle]))
    }

    private func repoRootForTests() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    // MARK: - macOS 27.3+ System & App Protection Override

    func testControlPermissionResolveMappingCoversAllCases() {
        // Pre-27.3: AX trust alone is full access; the wildcard check is irrelevant.
        XCTAssertEqual(ControlPermission.resolve(usesOverride: false, axTrusted: false, trustedForAllApps: false), .notGranted)
        XCTAssertEqual(ControlPermission.resolve(usesOverride: false, axTrusted: false, trustedForAllApps: true), .notGranted)
        XCTAssertEqual(ControlPermission.resolve(usesOverride: false, axTrusted: true, trustedForAllApps: false), .granted)
        XCTAssertEqual(ControlPermission.resolve(usesOverride: false, axTrusted: true, trustedForAllApps: true), .granted)

        // macOS 27.3+: AX trusted but wildcard target not trusted => Choose Apps only.
        XCTAssertEqual(ControlPermission.resolve(usesOverride: true, axTrusted: false, trustedForAllApps: false), .notGranted)
        XCTAssertEqual(ControlPermission.resolve(usesOverride: true, axTrusted: false, trustedForAllApps: true), .notGranted)
        XCTAssertEqual(ControlPermission.resolve(usesOverride: true, axTrusted: true, trustedForAllApps: false), .chosenAppsOnly)
        XCTAssertEqual(ControlPermission.resolve(usesOverride: true, axTrusted: true, trustedForAllApps: true), .granted)
    }

    func testControlPermissionSettingsNameForOverrideAndLegacy() {
        XCTAssertEqual(ControlPermission.settingsName(usesOverride: true), "System & App Protection Override")
        XCTAssertEqual(ControlPermission.settingsName(usesOverride: false), "Accessibility")
        XCTAssertEqual(ControlPermission.settingsName, ControlPermission.settingsName(usesOverride: ControlPermission.usesProtectionOverride))
        XCTAssertEqual(PermissionKind.accessibility.title, ControlPermission.settingsName)
        XCTAssertTrue(ControlPermission.guidance.contains("System & App Protection Override"))
        XCTAssertTrue(ControlPermission.guidance.contains("Choose Apps"))
        XCTAssertTrue(ControlPermission.guidance.contains("Override System Protections"))
    }

    func testLimitedAccessibilityIsNotCountedAsGranted() {
        XCTAssertFalse(PermissionState.limited.isGranted)
        XCTAssertTrue(PermissionState.granted.isGranted)

        let limited = TCCPreflightResult(
            microphone: .granted,
            inputMonitoring: .granted,
            accessibility: .limited,
            systemAudio: .notDetermined,
            calendar: .notDetermined
        )
        XCTAssertEqual(limited.coreGrantedCount, 2, "Limited accessibility must not count toward the 3 core permissions")
        XCTAssertFalse(limited.isHealthy)
        XCTAssertEqual(limited.brokenPermissions, [.accessibility])
        XCTAssertEqual(limited.state(for: .accessibility), .limited)
    }

    @MainActor
    func testLimitedAccessibilityBlocksOnboardingCompletionAndOpensSettings() async throws {
        let permissions = FakePermissions(
            status: TCCPreflightResult(
                microphone: .granted,
                inputMonitoring: .granted,
                accessibility: .limited,
                systemAudio: .notDetermined,
                calendar: .notDetermined
            ),
            grantOnRequest: false
        )
        let dataRoot = try makeTempDirectory()
        let fixture = makeFixture()
        let (downloader, _) = makeDownloader(fixture: fixture, dataRoot: dataRoot, diskBytes: 16_000_000_000)
        let model = OnboardingFlowModel(
            manifest: fixture.manifest,
            permissions: permissions,
            diskSpaceProvider: FakeDiskSpace(bytes: 16_000_000_000),
            downloader: downloader,
            launchAtLogin: FakeLaunchAtLogin(),
            tapVerifier: FakeTapVerifier(result: .success(peakMagnitude: 0.24)),
            stateStore: makeStateStore(),
            dataRoot: dataRoot
        )
        await model.performDownload()
        XCTAssertTrue(model.isDownloadComplete)
        XCTAssertTrue(model.accessibilityLimited)
        XCTAssertEqual(model.coreGrantedCount, 2)
        XCTAssertEqual(model.coreStepLabel, "2 of 3 done")
        XCTAssertFalse(model.canFinish, "Limited accessibility must keep Finish disabled")
        XCTAssertFalse(model.finishSetup())

        // Requesting accessibility while limited must open System Settings and not report granted.
        await model.requestPermission(.accessibility)
        XCTAssertTrue(permissions.openedSettings.contains(.accessibility))
        XCTAssertEqual(model.tcc.accessibility, .limited)
        XCTAssertFalse(model.canFinish)
    }

    // MARK: - Onboarding flow model

    @MainActor
    func testOnboardingFlowStepsVerificationAndCompletion() async throws {
        let dataRoot = try makeTempDirectory()
        let fixture = makeFixture()
        let suite = "openwispr-onboarding-tests-\(UUID().uuidString)"
        defaultsSuites.append(suite)
        let store = OnboardingStateStore(defaults: UserDefaults(suiteName: suite)!)

        let permissions = FakePermissions(status: TCCPreflightResult(microphone: .notDetermined, inputMonitoring: .denied, accessibility: .denied))
        let launchAtLogin = FakeLaunchAtLogin()
        let (downloader, _) = makeDownloader(fixture: fixture, dataRoot: dataRoot, diskBytes: 16_000_000_000)
        let model = OnboardingFlowModel(
            manifest: fixture.manifest,
            permissions: permissions,
            diskSpaceProvider: FakeDiskSpace(bytes: 16_000_000_000),
            downloader: downloader,
            launchAtLogin: launchAtLogin,
            tapVerifier: FakeTapVerifier(result: .success(peakMagnitude: 0.24)),
            stateStore: store,
            dataRoot: dataRoot
        )

        // Initial state: 0 / 3 steps checked, Finish disabled.
        XCTAssertEqual(model.coreStepLabel, "0 of 3 done")
        XCTAssertFalse(model.canFinish)
        XCTAssertFalse(model.finishSetup())

        // Sequential permission grants.
        await model.requestPermission(.microphone)
        XCTAssertEqual(model.tcc.microphone, .granted)
        XCTAssertEqual(model.coreGrantedCount, 1)
        await model.requestPermission(.inputMonitoring)
        await model.requestPermission(.accessibility)
        XCTAssertEqual(model.coreGrantedCount, 3)
        XCTAssertEqual(model.coreStepLabel, "3 of 3 done")

        // CoreAudio self-tap verification chime succeeds.
        await model.verifySystemAudio()
        XCTAssertEqual(model.systemAudioVerification, .verified(peak: 0.24))
        XCTAssertTrue(model.systemAudioVerified)

        // Launch at login toggle.
        model.setLaunchAtLogin(true)
        XCTAssertTrue(model.launchAtLoginEnabled)
        XCTAssertTrue(launchAtLogin.isEnabled)
        model.setLaunchAtLogin(false)
        XCTAssertFalse(model.launchAtLoginEnabled)

        // ALTGR warning surfaces only for Right Option.
        model.externalKeyboardFallback = .rightOption
        XCTAssertTrue(model.isAltGrWarningVisible)
        model.externalKeyboardFallback = .rightCommand
        XCTAssertFalse(model.isAltGrWarningVisible)

        // Download Full Bundle -> Finish enabled -> persisted completion.
        XCTAssertFalse(model.canFinish, "Cannot finish before models are downloaded")
        await model.performDownload()
        XCTAssertEqual(model.downloadPhase, .complete)
        XCTAssertTrue(model.canFinish)
        XCTAssertTrue(model.finishSetup())
        XCTAssertTrue(model.isComplete)
        XCTAssertTrue(store.isComplete)

        // A fresh store read reflects completion.
        XCTAssertTrue(OnboardingStateStore(defaults: UserDefaults(suiteName: suite)!).isComplete)

        // Silent-zero verifier surfaces the recovery warning state.
        let silentModel = OnboardingFlowModel(
            manifest: fixture.manifest,
            permissions: permissions,
            diskSpaceProvider: FakeDiskSpace(bytes: 16_000_000_000),
            downloader: downloader,
            launchAtLogin: launchAtLogin,
            tapVerifier: FakeTapVerifier(result: .silentZero),
            stateStore: store,
            dataRoot: dataRoot
        )
        await silentModel.verifySystemAudio()
        XCTAssertEqual(silentModel.systemAudioVerification, .silentZero)
        XCTAssertFalse(silentModel.systemAudioVerified)
    }

    @MainActor
    func testCancellingADownloadIsNotAnError() async throws {
        /// Ends a cancelled transfer the way URLSession does.
        struct Stalled: ModelFileTransport {
            func download(from url: URL, to partialURL: URL, resumeOffset: Int64, onProgress: @escaping @Sendable (Int64) -> Void) async throws {
                do { try await Task.sleep(for: .seconds(60)) } catch { throw URLError(.cancelled) }
            }
        }
        let dataRoot = try makeTempDirectory()
        let fixture = makeFixture()
        let disk = FakeDiskSpace(bytes: 20_000_000_000)
        let model = OnboardingFlowModel(
            manifest: fixture.manifest,
            permissions: FakePermissions(status: TCCPreflightResult(microphone: .granted, inputMonitoring: .granted, accessibility: .granted)),
            diskSpaceProvider: disk,
            downloader: ModelDownloader(manifest: fixture.manifest, dataRoot: dataRoot, diskGuard: DiskSpaceGuard(provider: disk), transport: Stalled()),
            launchAtLogin: FakeLaunchAtLogin(),
            tapVerifier: FakeTapVerifier(result: .success(peakMagnitude: 0.2)),
            stateStore: makeStateStore(),
            dataRoot: dataRoot
        )
        model.startDownload()
        try await Task.sleep(for: .milliseconds(200))
        model.cancelDownload()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(model.downloadPhase, .idle)
    }
}
