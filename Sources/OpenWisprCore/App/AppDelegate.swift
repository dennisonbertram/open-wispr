import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import OpenWisprKit

/// AppKit lifecycle owner: opens the database, builds the shell (Flow Bar, menu bar,
/// main window), wires `AppActions`, runs launch preflight, and owns the dictation +
/// meeting capture coordinators.
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var database: DatabaseManager?
    // Internal so tests can drive the meeting paths without launching the app.
    internal(set) public var model: AppModel!
    private var actions = AppActions()
    private var flowBar: FlowBarController!
    private var menuBar: MenuBarController!
    private var mainWindow: MainWindowController!
    private var cancellables = Set<AnyCancellable>()
    private var workspaceObservers: [NSObjectProtocol] = []

    // STEP-02: onboarding & launch preflight
    private let permissionsService: SystemPermissionsService = SystemPermissionsService()
    private var onboardingModel: OnboardingFlowModel?
    private var onboardingWindow: NSWindow?

    // STEP-03/04: hotkey + local dictation ML
    private var hotkeyCoordinator: HotkeyCoordinator!
    private var hotkeyRetryTimer: Timer?
    private var hotkeyStatusTimer: Timer?
    private var dictationAudioCapture: DictationAudioCapture!
    private var dictationPipeline: DictationPipeline!
    private var parakeetTranscriber: FluidAudioParakeetTranscriber!
    private var qwenCleaner: MLXQwenCleaner?

    // STEP-05: meetings
    var meetingCapture: MeetingCaptureController!
    private var pendantWarning: String?
    private var dualEngine: DualChannelAudioEngine!
    var meetingDetector: MeetingDetector!
    private var meetingBanner: MeetingBannerController!
    private let meetingEnded = MeetingEndedController()
    private var diarizer: FluidAudioDiarizer?
    private var postMeetingDiarizer: PostMeetingDiarizer?
    private var hasMeasuredOldMeetings = false
    private var onboardingInitialKeys: (primary: OnboardingPTTKey, secondary: OnboardingPTTKey)?
    /// Whether the open Setup window is the first run, not a later visit.
    private var isFirstSetup = false
    private var modelPreparation: Task<Void, Never>?

    // STEP-08: settings, BYO routing, privacy badges & wipe
    private let keychainStore: any KeychainStore = SystemKeychainStore()
    private let byoSettingsStore = BYOSettingsStore()
    private var byoClient: OptionalBYOClient!
    private var dictationCleaner: BYODictationCleaner!

    private let logger = PrivacyLogger(category: .app)

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        let openedDatabase: DatabaseManager?
        do {
            openedDatabase = try DatabaseManager()
        } catch {
            logger.log(.databaseOpened, detail: "open failed")
            openedDatabase = nil
        }
        database = openedDatabase

        model = AppModel(database: openedDatabase)
        actions = makeActions()
        model.chat.modelAccess = { [weak self] in self?.chatModelAccess() }
        byoClient = OptionalBYOClient(keychain: keychainStore)
        refreshPrivacyStatus()
        if let openedDatabase {
            // Loudness has to be measured before old audio is deleted.
            Task { [weak self] in
                let added = await Task.detached(priority: .utility) {
                    VoiceLevels.saveMissing(database: openedDatabase)
                }.value
                self?.hasMeasuredOldMeetings = true
                self?.purgeExpiredAudio()
                if added { self?.model.bumpDataRevision() }
            }
        }

        MeetExtension().refresh()

        flowBar = FlowBarController(initialState: .idle)
        menuBar = MenuBarController(model: model, actions: actions)
        mainWindow = MainWindowController(model: model, actions: actions)
        AppMenu.install(target: self)

        // Keep the Flow Bar in sync with model state.
        model.$flowBarState
            .receive(on: DispatchQueue.main) // RunLoop.main would wait until an open menu closes.
            .sink { [weak self] state in
                self?.renderFlowBar(state)
            }
            .store(in: &cancellables)
        model.$isRecordingMeeting
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.renderFlowBar(self.model.flowBarState)
            }
            .store(in: &cancellables)
        flowBar.panel.onClick = { [weak self] in
            guard let self, let coordinator = self.hotkeyCoordinator, !coordinator.isDictating else { return }
            self.flowBar.popUp(RecentDictationsMenu(
                dictations: self.model.dictations,
                paste: { [weak coordinator] in coordinator?.paste($0) },
                copyLast: { [weak coordinator] in coordinator?.copyLastDictation() },
                openHistory: { [weak self, weak coordinator] in
                    // Opening the window would take the cursor away from a dictation that has just started.
                    guard coordinator?.isDictating != true else { return }
                    self?.actions.openMainWindow(.history)
                }
            ))
        }
        flowBar.onAutoDismiss = { [weak self] in
            self?.model.flowBarState = .idle
        }
        renderFlowBar(model.flowBarState)

        logger.log(.appLaunched, detail: "schema v\(openedDatabase?.appliedSchemaVersion ?? 0)")

        configureDictationPipeline(database: openedDatabase)
        configureMeetingCapture(database: openedDatabase)
        resumePendingMeetingFinalizations()
        observePendant()
        hotkeyCoordinator = HotkeyCoordinator(model: model, configuration: currentHotkeyConfiguration())
        wireDictation()
        prepareDictationModels()
        wireMeetingPrivateDictation()

        refreshLaunchPreflight()
        mainWindow.show()
        if !OnboardingStateStore().isComplete {
            showOnboarding()
        } else {
            meetingDetector?.startMonitoring()
        }
        // Start the event tap immediately (also during onboarding) and keep retrying
        // until macOS grants Input Monitoring/Accessibility, so fn works in the
        // onboarding practice box as soon as permissions are granted.
        attemptHotkeyStart()
        startHotkeyStatusTimer()
    }

    private func startHotkeyStatusTimer() {
        let timer = Timer(timeInterval: 0.75, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshHotkeyStatus()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        hotkeyStatusTimer = timer
        refreshHotkeyStatus()
    }

    private func refreshHotkeyStatus() {
        let active = hotkeyCoordinator?.isActive ?? false
        if model.hotkeyListenerActive != active { model.hotkeyListenerActive = active }
        if let onboardingModel, onboardingModel.listenerActive != active {
            onboardingModel.listenerActive = active
        }
        if active {
            hotkeyRetryTimer?.invalidate()
            hotkeyRetryTimer = nil
        } else if hotkeyCoordinator != nil {
            // Re-arm automatically if the tap died or permissions are granted later.
            startHotkeyRetryIfNeeded()
        }
    }

    private func attemptHotkeyStart() {
        guard let hotkeyCoordinator else { return }
        if hotkeyCoordinator.isActive {
            hotkeyRetryTimer?.invalidate()
            hotkeyRetryTimer = nil
            return
        }
        _ = hotkeyCoordinator.start()
        if hotkeyCoordinator.isActive {
            hotkeyRetryTimer?.invalidate()
            hotkeyRetryTimer = nil
        } else {
            startHotkeyRetryIfNeeded()
        }
    }

    private func startHotkeyRetryIfNeeded() {
        guard hotkeyRetryTimer == nil else { return }
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.attemptHotkeyStart()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        hotkeyRetryTimer = timer
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        mainWindow?.show()
        return true
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationWillTerminate(_ notification: Notification) {
        hotkeyRetryTimer?.invalidate()
        hotkeyRetryTimer = nil
        hotkeyStatusTimer?.invalidate()
        hotkeyStatusTimer = nil
        meetingDetector?.stopMonitoring()
        stopCapture()
        hotkeyCoordinator?.stop()
        menuBar?.invalidate()
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
        try? database?.close()
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        true
    }

    // MARK: - Launch preflight & onboarding

    private func refreshLaunchPreflight() {
        let tcc = permissionsService.currentStatus()
        let orphaned = (try? database?.orphanedMeetings()) ?? []
        let onboardingComplete = OnboardingStateStore().isComplete
        model.recoveryBanners = LaunchRecovery.banners(tcc: tcc, orphanedMeetings: orphaned)
        updatePermissionHealth(tcc)
        if !onboardingComplete {
            model.recoveryBanners.removeAll { $0.kind == .tccReset }
        }
        if !model.recoveryBanners.isEmpty {
            PrivacyLogger(category: .app).log(.recoveryBannerShown, detail: "count=\(model.recoveryBanners.count)")
        }
    }

    /// Keeps the sidebar and menu bar badge in step with the live status Settings shows.
    private func updatePermissionHealth(_ tcc: TCCPreflightResult) {
        let health: TCCHealthStatus = tcc.isHealthy
            ? .ok
            : .reset(affected: tcc.brokenPermissions.map(\.title))
        if model.tccHealth != health { model.tccHealth = health }
    }

    public func applicationDidBecomeActive(_ notification: Notification) {
        updatePermissionHealth(permissionsService.currentStatus())
    }

    public func showOnboarding() {
        if let window = onboardingWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            onboardingModel?.refreshPermissions()
            return
        }
        let flowModel = OnboardingFlowModel()
        let keys = currentHotkeyConfiguration()
        flowModel.primaryPTTKey = OnboardingPTTKey(rawValue: keys.primaryKey.rawValue) ?? .fn
        flowModel.externalKeyboardFallback = keys.secondaryKey.flatMap { OnboardingPTTKey(rawValue: $0.rawValue) } ?? .rightCommand
        flowModel.onPermissionsChanged = { [weak self, weak flowModel] in
            if let tcc = flowModel?.tcc { self?.updatePermissionHealth(tcc) }
            self?.attemptHotkeyStart()
        }
        onboardingInitialKeys = (flowModel.primaryPTTKey, flowModel.externalKeyboardFallback)
        isFirstSetup = !flowModel.isComplete
        flowModel.onHotkeySelectionChanged = { [weak self] in
            self?.applyOnboardingHotkeySelection()
        }
        onboardingModel = flowModel
        let rootView = OnboardingView(model: flowModel) { [weak self] in
            self?.onboardingFinished()
        }
        let controller = NSHostingController(rootView: rootView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "OpenWispr Setup"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 680, height: 620)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.center()
        onboardingWindow = window
        model.onboardingPresented = true
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func onboardingFinished() {
        if let onboarding = onboardingModel {
            let defaults = UserDefaults.standard
            // Setup can be opened again later. It must not undo choices made in Settings.
            if isFirstSetup || onboarding.primaryPTTKey != onboardingInitialKeys?.primary {
                defaults.set(Self.mapPTTKey(onboarding.primaryPTTKey).rawValue, forKey: AppPreferenceKeys.primaryPTTKey)
            }
            if isFirstSetup || onboarding.externalKeyboardFallback != onboardingInitialKeys?.secondary {
                defaults.set(Self.mapPTTKey(onboarding.externalKeyboardFallback).rawValue, forKey: AppPreferenceKeys.secondaryPTTKey)
            }
            if isFirstSetup {
                defaults.set(ActivationMode.hold.rawValue, forKey: AppPreferenceKeys.activationMode)
                if onboarding.rawASRRecommended {
                    defaults.set(true, forKey: AppPreferenceKeys.rawASROnly)
                    defaults.set(true, forKey: AppPreferenceKeys.rawASRSetBySetup)
                }
            } else if defaults.bool(forKey: AppPreferenceKeys.rawASRSetBySetup), onboarding.selectedTier == .full, onboarding.downloadPhase == .complete {
                // They just moved from Light to Full, so turn on the cleanup they downloaded.
                defaults.set(false, forKey: AppPreferenceKeys.rawASROnly)
                defaults.removeObject(forKey: AppPreferenceKeys.rawASRSetBySetup)
            }
            applyPreferences()
        }
        onboardingWindow?.close()
        onboardingWindow = nil
        onboardingModel = nil
        model.onboardingPresented = false
        refreshLaunchPreflight()
        // Models downloaded during onboarding must become usable without a relaunch.
        refreshMLServicesAfterModelDownload()
        attemptHotkeyStart()
        meetingDetector?.startMonitoring()
        mainWindow.show()
    }

    /// Rebuilds local ML services after onboarding downloads models so Qwen3-4B
    /// cleanup, Parakeet meeting transcription, and diarization work immediately.
    private func refreshMLServicesAfterModelDownload() {
        configureDictationPipeline(database: database)
        wireDictation()
        prepareDictationModels()
        let modelsRoot = DatabaseManager.defaultDataDirectory().appendingPathComponent("models", isDirectory: true)
        let diarizerInstance: FluidAudioDiarizer? = FluidAudioDiarizer.modelsInstalled(modelsRoot: modelsRoot)
            ? FluidAudioDiarizer(modelsRoot: modelsRoot)
            : nil
        diarizer = diarizerInstance
        let meetingTranscriber: (any DictationTranscribing)? = FluidAudioParakeetTranscriber.modelsInstalled(modelsRoot: modelsRoot)
            ? parakeetTranscriber
            : nil
        if let database {
            postMeetingDiarizer = PostMeetingDiarizer(
                database: database,
                diarizer: diarizerInstance,
                transcriber: meetingTranscriber
            )
        }
        meetingCapture?.setDraftTranscriber(meetingTranscriber)
    }

    private static func mapPTTKey(_ key: OnboardingPTTKey) -> PTTKey {
        switch key {
        case .fn: return .fn
        case .rightCommand: return .rightCommand
        case .rightOption: return .rightOption
        case .f13: return .f13
        case .f14: return .f14
        case .f15: return .f15
        case .f16: return .f16
        case .f17: return .f17
        case .f18: return .f18
        case .f19: return .f19
        }
    }

    // MARK: - Menu actions

    @objc public func openSettingsMenu(_ sender: Any?) {
        model.selectedSection = .settings
        mainWindow.show()
    }

    @objc public func showMeetingsMenu(_ sender: Any?) {
        model.selectedSection = .meetings
        mainWindow.show()
    }

    @objc public func showDictionaryMenu(_ sender: Any?) {
        model.selectedSection = .dictionary
        mainWindow.show()
    }

    @objc public func showOnboardingMenu(_ sender: Any?) {
        showOnboarding()
    }

    @objc public func focusSearchMenu(_ sender: Any?) {
        model.selectedSection = .meetings
        mainWindow.show()
        model.requestSearchFocus()
    }

    // MARK: - Actions

    func makeActions() -> AppActions {
        var actions = AppActions()
        actions.startRecording = { [weak self] in
            self?.startManualMeeting()
        }
        actions.startOmiRecording = { [weak self] in
            self?.startOmiMeeting()
        }
        actions.stopRecording = { [weak self] in
            self?.stopActiveMeeting(reason: .userStopped, toast: nil)
        }
        actions.openMainWindow = { [weak self] section in
            guard let self, let model = self.model else { return }
            if let section {
                model.selectedSection = section
            }
            self.mainWindow.show()
        }
        actions.closePopover = { [weak self] in
            self?.menuBar?.closePopover()
        }
        actions.copyLastDictation = { [weak self] in
            self?.hotkeyCoordinator?.copyLastDictation()
        }
        actions.deleteMeeting = { [weak self] id in
            self?.deleteMeeting(id: id)
        }
        actions.requestSearchFocus = { [weak self] in
            self?.model?.requestSearchFocus()
        }
        actions.handleRecoveryAction = { [weak self] action in
            self?.handleRecovery(action)
        }
        actions.setRoomDiarize = { [weak self] meetingID, enabled in
            self?.setRoomDiarize(meetingID: meetingID, enabled: enabled)
        }
        actions.applySpeakerRename = { [weak self] meetingID, from, to, rememberVoice in
            self?.applySpeakerChange(meetingID: meetingID, from: from, to: to, merge: false, rememberVoice: rememberVoice)
        }
        actions.applySpeakerMerge = { [weak self] meetingID, source, target, rememberVoice in
            self?.applySpeakerChange(meetingID: meetingID, from: source, to: target, merge: true, rememberVoice: rememberVoice)
        }
        actions.generateSummary = { [weak self] meetingID, regenerate in
            self?.generateSummary(meetingID: meetingID, regenerate: regenerate)
        }
        actions.copyMarkdown = { [weak self] meetingID in
            self?.copyMarkdown(meetingID: meetingID)
        }
        actions.exportMarkdown = { [weak self] meetingID in
            self?.exportMarkdown(meetingID: meetingID)
        }
        actions.applyHotkeyConfiguration = { [weak self] config in
            self?.hotkeyCoordinator?.updateConfiguration(config)
        }
        actions.applyPreferences = { [weak self] in
            self?.applyPreferences()
        }
        actions.openOnboarding = { [weak self] in
            self?.showOnboarding()
        }
        actions.waitForModelLoading = { [weak self] in
            self?.hotkeyCoordinator?.stop() // No new dictation can start another load.
            // No new question either. Nothing may still be reading the model files when they are removed.
            self?.model?.chat.modelAccess = { nil }
            await self?.model?.chat.stopAndWait()
            await self?.modelPreparation?.value
            await self?.qwenCleaner?.waitForLoad()
        }
        actions.prepareForWipe = { [weak self] in
            self?.prepareForWipe()
        }
        actions.wipeDidComplete = { [weak self] summary in
            self?.wipeDidComplete(summary)
        }
        return actions
    }

    // MARK: - STEP-04 local dictation pipeline

    private func configureDictationPipeline(database: DatabaseManager?) {
        let modelsRoot = DatabaseManager.defaultDataDirectory().appendingPathComponent("models", isDirectory: true)
        let transcriber = FluidAudioParakeetTranscriber(modelsRoot: modelsRoot)
        parakeetTranscriber = transcriber
        let qwenDirectory = MLXQwenCleaner.modelDirectory(modelsRoot: modelsRoot)
        let cleaner: MLXQwenCleaner? = MLXQwenCleaner.modelsInstalled(modelDirectory: qwenDirectory)
            ? MLXQwenCleaner(modelDirectory: qwenDirectory)
            : nil
        qwenCleaner = cleaner
        dictationCleaner = BYODictationCleaner(
            client: byoClient,
            settings: byoSettingsStore,
            keychain: keychainStore,
            localFallback: cleaner
        )
        dictationPipeline = DictationPipeline(
            transcriber: transcriber,
            cleaner: dictationCleaner,
            dictionaryProvider: { (try? database?.activeDictionaryEntries()) ?? [] }
        )
        dictationAudioCapture = DictationAudioCapture()
    }

    private func wireDictation() {
        let capture = dictationAudioCapture!
        let pipeline = dictationPipeline!
        let transcriber = parakeetTranscriber!
        let qwen = qwenCleaner
        hotkeyCoordinator.beginAudioCapture = { [weak self] in
            capture.start()
            self?.prepareDictationModels()
            self?.logger.log(.audioEngine, detail: "ptt capture started")
        }
        flowBar?.levels = { capture.levels($0) }
        hotkeyCoordinator.cancelAudioCapture = {
            capture.cancel()
        }
        // One entry per released key, taken in the same order.
        var recordings: [[Float]] = []
        hotkeyCoordinator.endAudioCapture = { recordings.append(capture.stopAndDrain()) }
        hotkeyCoordinator.dictationProvider = { [weak self] heldMs in
            let samples = recordings.isEmpty ? [] : recordings.removeFirst()
            guard let self else {
                return nil
            }
            self.logger.log(.audioEngine, detail: "ptt drained samples=\(samples.count) heldMs=\(heldMs)")
            guard !samples.isEmpty else {
                return nil
            }
            let rawOnly = UserDefaults.standard.bool(forKey: "com.openwispr.rawASROnly")
            if await !transcriber.isModelLoaded() {
                // The key may be down again by now. That press owns the pill.
                if self.model.flowBarState == .processing { self.model.flowBarState = .warming }
                await transcriber.prepare()
                if self.model.flowBarState == .warming { self.model.flowBarState = .processing }
            }
            do {
                let result = try await pipeline.process(samples: samples, rawOnly: rawOnly)
                self.logger.log(.inference, detail: "dictation llm=\(result.usedLLM) fallback=\(result.guardrailFallback)")
                let finalText = result.cleanedText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !finalText.isEmpty else {
                    self.logger.log(.inference, detail: "dictation skipped: empty transcript")
                    return nil
                }
                await qwen?.unloadIfIdle()
                return (finalText, result.rawText)
            } catch {
                self.logger.log(.inference, detail: "dictation pipeline failed")
                return nil
            }
        }
    }

    /// Loads the dictation models in the background, so the user does not wait for them after speaking.
    private func prepareDictationModels() {
        let pipeline = dictationPipeline
        let rawOnly = UserDefaults.standard.bool(forKey: AppPreferenceKeys.rawASROnly)
        modelPreparation = Task(priority: .userInitiated) { await pipeline?.prepare(rawOnly: rawOnly) }
    }

    // MARK: - STEP-05 meeting capture & auto-detection

    private func configureMeetingCapture(database: DatabaseManager?) {
        guard let database else { return }
        let controller = MeetingCaptureController(database: database)
        meetingCapture = controller
        model.liveLevels = { controller.levels }
        let engine = DualChannelAudioEngine(controller: controller)
        engine.onNotice = { [weak self] message in
            self?.model.meetingAlert = message
            self?.showFlowBarToast(message)
        }
        dualEngine = engine

        controller.setEventHandler { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleMeetingEvent(event)
            }
        }

        let detector = MeetingDetector(database: database)
        meetingDetector = detector
        detector.isRecordingActive = { [weak self] in
            // A pendant that is still connecting counts: no call may start or arm an auto-stop.
            self?.model?.isRecordingMeeting == true || self?.model?.pendant.isRecording == true
        }
        detector.onStartRequested = { [weak self] candidate, _ in
            self?.startAutoDetectedMeeting(candidate: candidate)
        }
        detector.onAutoStopRequested = { [weak self] in
            self?.stopActiveMeeting(reason: .autoStopped, toast: "The call ended. Your meeting is saved.")
        }
        detector.isRecordingActive = { [weak self] in
            // A pendant that is still connecting counts: no call may start or arm an auto-stop.
            self?.model?.isRecordingMeeting == true || self?.model?.pendant.isRecording == true
        }
        meetingBanner = MeetingBannerController(
            onStart: { [weak self] in self?.meetingDetector?.startPendingMeeting() },
            onCopyNotice: { [weak self] in
                self?.meetingDetector?.copyNoticeToPasteboard(localOnly: self?.model?.privacyStatus.isLocalOnly ?? false)
                self?.showFlowBarToast("Copied meeting notice")
            },
            onIgnoreApp: { [weak self] in self?.meetingDetector?.ignorePendingApp() },
            onDismiss: { [weak self] in self?.meetingDetector?.dismissBanner() }
        )

        Publishers.CombineLatest(detector.$pendingCandidate, detector.$countdownRemainingMs)
            .receive(on: RunLoop.main)
            .sink { [weak self] candidate, remaining in
                if candidate != nil { self?.meetingEnded.close() } // Both use the same corner.
                self?.meetingBanner.update(candidate: candidate, countdownRemainingMs: remaining)
            }
            .store(in: &cancellables)

        let sleepToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleWillSleep() }
        }
        let wakeToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleDidWake() }
        }
        workspaceObservers.append(contentsOf: [sleepToken, wakeToken])

        // STEP-06: post-meeting PyAnnote + WeSpeaker diarization (ANE).
        let modelsRoot = DatabaseManager.defaultDataDirectory().appendingPathComponent("models", isDirectory: true)
        let diarizerInstance: FluidAudioDiarizer? = FluidAudioDiarizer.modelsInstalled(modelsRoot: modelsRoot)
            ? FluidAudioDiarizer(modelsRoot: modelsRoot)
            : nil
        diarizer = diarizerInstance
        let meetingTranscriber: (any DictationTranscribing)? = FluidAudioParakeetTranscriber.modelsInstalled(modelsRoot: modelsRoot)
            ? parakeetTranscriber
            : nil
        postMeetingDiarizer = PostMeetingDiarizer(
            database: database,
            diarizer: diarizerInstance,
            transcriber: meetingTranscriber
        )
        controller.setDraftTranscriber(meetingTranscriber)
    }

    // MARK: - STEP-06 diarization, rename & voiceprints

    private func resumePendingMeetingFinalizations() {
        guard let controller = meetingCapture else { return }
        let resumed = (try? controller.resumePendingFinalizations { [weak self] meetingID in
            self?.schedulePostMeetingDiarization(meetingID: meetingID)
        }) ?? []
        if !resumed.isEmpty {
            logger.log(.meeting, detail: "resumed pending finalization count=\(resumed.count)")
        }
    }

    private func schedulePostMeetingDiarization(meetingID: String) {
        guard !model.finishingMeetingIDs.contains(meetingID) else { return }
        model.finishingMeetingIDs.insert(meetingID)
        let controller = meetingCapture
        let database = database
        Task { @MainActor [weak self] in
            defer { self?.model.finishingMeetingIDs.remove(meetingID) }
            guard let self else { return }
            var changed = false
            if let database {
                await Task.detached { VoiceLevels.save(meetingID: meetingID, database: database) }.value
                self.model.bumpDataRevision()
            }
            if let post = self.postMeetingDiarizer, post.diarizer != nil || post.transcriber != nil {
                let remoteSamples = (try? controller?.readAudio(meetingID: meetingID, channel: .remote)) ?? []
                let micSamples = (try? controller?.readAudio(meetingID: meetingID, channel: .you)) ?? []
                var meetSpeech: [MeetSpeech] = []
                let audioRoot = DatabaseManager.defaultDataDirectory().appendingPathComponent("audio", isDirectory: true)
                if let meeting = try? database?.meeting(id: meetingID), let directory = meeting.audioDirectory(in: audioRoot),
                   ![MeetingPlatform.zoom, .slackHuddle].map(\.rawValue).contains(meeting.platform) {
                    meetSpeech = await Task.detached {
                        MeetSpeakerNames.speech(inAudioDirectory: directory)
                    }.value
                }
                if !remoteSamples.isEmpty || !micSamples.isEmpty {
                    changed = await post.processMeeting(
                        meetingID: meetingID,
                        remoteSamples: remoteSamples,
                        youSamples: micSamples,
                        meetSpeech: meetSpeech
                    )
                }
                if let meeting = try? database?.meeting(id: meetingID), meeting.roomDiarize, !micSamples.isEmpty {
                    let roomChanged = await post.applyRoomDiarization(meetingID: meetingID, micSamples: micSamples)
                    changed = changed || roomChanged
                }
            }
            _ = try? controller?.completeFinalization(meetingID: meetingID)
            self.model.bumpDataRevision()
            self.model.reloadMeetings()
            if changed {
                self.logger.log(.inference, detail: "post-meeting processing applied")
            }
            // One-way Obsidian auto-export on meeting completion (refreshed after summaries).
            self.autoExportMarkdownIfConfigured(meetingID: meetingID)
            // STEP-07: auto-summarize meetings >= 30 s locally with Qwen3-4B or validated BYO.
            self.autoSummarizeIfEligible(meetingID: meetingID)
            // Retention policy cleanup (SQLite transcripts always remain intact).
            self.purgeExpiredAudio(after: meetingID)
        }
    }

    /// Waits until nothing still has to read the audio. The last meeting to finish processing calls this again.
    private func purgeExpiredAudio(after meetingID: String? = nil) {
        guard let database, hasMeasuredOldMeetings, model.finishingMeetingIDs.allSatisfy({ $0 == meetingID }) else { return }
        AudioRetentionService(database: database, dataRoot: DatabaseManager.defaultDataDirectory())
            .purgeExpiredAudio()
    }

    // MARK: - STEP-07 summaries, Markdown export & search helpers

    private var summaryTask: Task<Void, Never>?
    /// Meetings that ended while another one was being summarized.
    private var waitingForSummary: [String] = []

    private func makeSummarizer() -> MeetingSummarizer? {
        guard let qwen = qwenCleaner else { return nil }
        return MeetingSummarizer(generator: SteppedGenerator(qwen, thinking: true))
    }

    /// Questions follow the summary setting: the user's own provider only where it already reads meetings.
    private func chatModelAccess() -> ChatModelAccess? {
        let config = byoSettingsStore.config(for: byoSettingsStore.summarySelection, keychain: keychainStore)
        let qwen = qwenCleaner
        let local: any LLMTextGenerating = qwen.map { SteppedGenerator($0) } ?? UnavailableLocalGenerator()
        if let config {
            return ChatModelAccess(generator: SummaryRoutingGenerator(client: byoClient, config: config, local: local))
        }
        guard let qwen else { return nil }
        return ChatModelAccess(
            generator: local,
            needsLoading: { await !qwen.isModelLoaded },
            load: { try await qwen.load() }
        )
    }

    private func autoSummarizeIfEligible(meetingID: String) {
        guard let database, let meeting = try? database.meeting(id: meetingID) else { return }
        guard meeting.summaryJSON == nil else { return }
        let duration = meeting.durationMs ?? 0
        guard MeetingSummaryPolicy.shouldAutoSummarize(durationMs: duration) else { return }
        let hasBYO = byoSettingsStore.config(for: byoSettingsStore.summarySelection, keychain: keychainStore) != nil
        guard qwenCleaner != nil || hasBYO else { return }
        guard (try? database.turns(meetingID: meetingID))?.isEmpty == false else { return }
        if model.summarizingMeetingID != nil {
            waitingForSummary.append(meetingID)
            return
        }
        generateSummary(meetingID: meetingID, regenerate: false)
    }

    nonisolated private static func encodeSummaryJSON(_ summary: MeetingSummary) -> String {
        (try? JSONEncoder().encode(summary)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    private func generateSummary(meetingID: String, regenerate: Bool) {
        guard let database else { return }
        guard model.summarizingMeetingID == nil else {
            model.summaryNotice = "A summary is already being generated. Wait for it to finish."
            return
        }
        guard let meeting = try? database.meeting(id: meetingID) else { return }
        if !regenerate, meeting.summaryJSON != nil { return }
        let turns = (try? database.turns(meetingID: meetingID)) ?? []
        let attendees = MeetingMarkdownBuilder.decodeAttendees(meeting.attendeesJSON)
        let byoConfig = byoSettingsStore.config(for: byoSettingsStore.summarySelection, keychain: keychainStore)
        let summarizer = makeSummarizer()
        guard byoConfig != nil || summarizer != nil else {
            model.summaryNotice = "Summaries need the Full download. Get it in Setup & Permissions."
            return
        }
        let client = byoClient!
        model.summarizingMeetingID = meetingID
        model.summaryNotice = nil
        summaryTask = Task { @MainActor [weak self] in
            defer {
                self?.model.summarizingMeetingID = nil
                while let self, self.model.summarizingMeetingID == nil, !self.waitingForSummary.isEmpty {
                    self.autoSummarizeIfEligible(meetingID: self.waitingForSummary.removeFirst())
                }
            }
            do {
                let summary: MeetingSummary
                let source: SummarySource
                var fallbackNotice: String?
                var missedParts = false
                if let byoConfig {
                    // Route every part through BYO, falling back per call to local Qwen3-4B.
                    let localGenerator: any LLMTextGenerating = summarizer?.generator ?? UnavailableLocalGenerator()
                    let routing = SummaryRoutingGenerator(client: client, config: byoConfig, local: localGenerator)
                    let routedSummarizer = MeetingSummarizer(generator: routing, chunkTokens: MeetingSummarizer.providerChunkTokenLimit)
                    let result = try await routedSummarizer.summarize(meeting: meeting, turns: turns, attendees: attendees)
                    summary = result.summary
                    missedParts = result.missedChunks > 0
                    if routing.usedFallback && routing.usedBYO {
                        source = .mixedBYOAndLocal
                        fallbackNotice = "\(byoConfig.provider.title) didn’t answer every time, so this Mac wrote part of the summary."
                    } else if routing.usedFallback {
                        source = .localQwen
                        fallbackNotice = "\(byoConfig.provider.title) didn’t answer, so this Mac wrote the summary."
                    } else {
                        source = byoConfig.provider.summarySource
                    }
                    if routing.usedFallback {
                        self?.logger.log(.byoRequest, detail: "summary fallback to local")
                    }
                    self?.logger.log(.inference, detail: "byo summary chunks=\(result.chunkCount)")
                } else if let summarizer {
                    let result = try await summarizer.summarize(meeting: meeting, turns: turns, attendees: attendees)
                    summary = result.summary
                    missedParts = result.missedChunks > 0
                    source = .localQwen
                    self?.logger.log(.inference, detail: "summary saved chunks=\(result.chunkCount)")
                } else {
                    throw DictationEngineError.modelsNotInstalled("Qwen3-4B 4-bit")
                }
                try Task.checkCancellation()
                if missedParts, meeting.summaryJSON != nil {
                    self?.model.summaryNotice = "The new summary was incomplete, so the earlier one was kept. Try again."
                    return
                }
                try database.setSummary(meetingID: meetingID, summary: summary, source: source)
                self?.model.summaryNotice = missedParts ? "Part of this meeting is missing from the summary. Regenerate it to try again." : fallbackNotice
                self?.model.bumpDataRevision()
                self?.model.reloadMeetings()
                self?.autoExportMarkdownIfConfigured(meetingID: meetingID)
            } catch {
                // The meeting was deleted, or everything is being erased.
                if Task.isCancelled { return }
                self?.model.summaryNotice = "Couldn’t write a summary: \(error.localizedDescription)"
                self?.logger.log(.inference, detail: "summary generation failed")
            }
        }
    }

    // MARK: - STEP-08 preferences, privacy badges & wipe

    private func refreshPrivacyStatus() {
        model?.privacyStatus = byoSettingsStore.privacyStatus(keychain: keychainStore)
    }

    private func currentHotkeyConfiguration() -> HotkeyConfiguration {
        let defaults = UserDefaults.standard
        let mode = ActivationMode(rawValue: defaults.string(forKey: AppPreferenceKeys.activationMode) ?? "") ?? .hold
        let primary = PTTKey(rawValue: defaults.string(forKey: AppPreferenceKeys.primaryPTTKey) ?? "") ?? .fn
        var secondary = defaults.string(forKey: AppPreferenceKeys.secondaryPTTKey).flatMap { PTTKey(rawValue: $0) }
        if secondary == primary { secondary = nil }
        let delay = HotkeyConfiguration.clampRestoreDelay(
            (defaults.object(forKey: AppPreferenceKeys.pasteRestoreDelayMs) as? Int) ?? HotkeyConfiguration.defaultRestoreDelayMs
        )
        return HotkeyConfiguration(
            activationMode: mode,
            primaryKey: primary,
            secondaryKey: secondary,
            pasteRestoreDelayMs: delay
        )
    }

    private func renderFlowBar(_ state: FlowBarState) {
        let hideDuringMeeting = UserDefaults.standard.bool(forKey: AppPreferenceKeys.hideFlowBarDuringScreenShare)
        let effective = FlowBarVisibilityPolicy.effectiveState(
            state,
            isMeetingRecording: model?.isRecordingMeeting ?? false,
            hideDuringScreenShare: hideDuringMeeting
        )
        flowBar?.render(effective)
    }

    private func applyOnboardingHotkeySelection() {
        guard let flowModel = onboardingModel else { return }
        let current = currentHotkeyConfiguration()
        let primary = Self.pttKey(from: flowModel.primaryPTTKey)
        // An untouched second key keeps its setting, which can be None.
        var secondary: PTTKey? = isFirstSetup || flowModel.externalKeyboardFallback != onboardingInitialKeys?.secondary
            ? Self.pttKey(from: flowModel.externalKeyboardFallback)
            : current.secondaryKey
        if secondary == primary { secondary = nil }
        let configuration = HotkeyConfiguration(
            activationMode: current.activationMode,
            primaryKey: primary,
            secondaryKey: secondary,
            pasteRestoreDelayMs: current.pasteRestoreDelayMs
        )
        hotkeyCoordinator?.updateConfiguration(configuration)
    }

    private static func pttKey(from key: OnboardingPTTKey) -> PTTKey {
        switch key {
        case .fn: return .fn
        case .rightCommand: return .rightCommand
        case .rightOption: return .rightOption
        case .f13: return .f13
        case .f14: return .f14
        case .f15: return .f15
        case .f16: return .f16
        case .f17: return .f17
        case .f18: return .f18
        case .f19: return .f19
        }
    }

    private func applyPreferences() {
        refreshPrivacyStatus()
        hotkeyCoordinator?.updateConfiguration(currentHotkeyConfiguration())
        meetingDetector?.instantAutoStart = UserDefaults.standard.bool(forKey: AppPreferenceKeys.instantAutoStart)
        model.reloadVoiceprints()
        model.bumpDataRevision()
    }

    /// Called BEFORE uninstall wipe deletes files: stop capture and close audio first.
    private func prepareForWipe() {
        model?.chat.stop()
        waitingForSummary.removeAll()
        summaryTask?.cancel()
        hotkeyRetryTimer?.invalidate()
        hotkeyRetryTimer = nil
        if let controller = meetingCapture, controller.isRecording {
            stopCapture()
            _ = controller.stopMeeting(reason: .userStopped)
        }
        dictationAudioCapture?.cancel()
        stopCapture()
        hotkeyCoordinator?.stop()
        meetingDetector?.stopMonitoring()
    }

    private func wipeDidComplete(_ summary: WipeSummary) {
        prepareForWipe()
        menuBar?.invalidate()
        logger.log(.wipe, detail: "freedBytes=\(summary.freedBytes)")
        NSApp.terminate(nil)
    }

    private func autoExportMarkdownIfConfigured(meetingID: String) {
        guard let database else { return }
        let folderPath = UserDefaults.standard.string(forKey: AppPreferenceKeys.obsidianFolder)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !folderPath.isEmpty else { return }
        let folder = URL(fileURLWithPath: folderPath, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return
        }
        do {
            _ = try MeetingExportService(database: database).autoExport(meetingID: meetingID, folder: folder)
            logger.log(.meeting, detail: "obsidian auto-export")
        } catch {
            logger.log(.meeting, detail: "obsidian auto-export failed")
        }
    }

    private func copyMarkdown(meetingID: String) {
        guard let database,
              let text = try? MeetingExportService(database: database).copyText(for: meetingID) else {
            showFlowBarToast("Couldn't build Markdown for this meeting")
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        showFlowBarToast("Copied Markdown")
        logger.log(.meeting, detail: "markdown copied")
    }

    private func exportMarkdown(meetingID: String) {
        guard let database, let meeting = try? database.meeting(id: meetingID) else { return }
        let panel = NSSavePanel()
        panel.title = "Export Meeting Markdown"
        panel.nameFieldStringValue = MarkdownExporter.fileName(for: meeting)
        panel.allowedContentTypes = [MarkdownExporter.markdownType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try MeetingExportService(database: database).exportMarkdown(meetingID: meetingID, to: url)
            showFlowBarToast("Exported \(url.lastPathComponent)")
            logger.log(.meeting, detail: "markdown exported")
        } catch {
            showFlowBarToast("Export failed")
            logger.log(.meeting, detail: "markdown export failed")
        }
    }

    private func setRoomDiarize(meetingID: String, enabled: Bool) {
        guard let database else { return }
        try? database.setRoomDiarize(meetingID: meetingID, enabled: enabled)
        model.reloadMeetings()
        model.bumpDataRevision()
        guard enabled, let post = postMeetingDiarizer, post.diarizer != nil else { return }
        let controller = meetingCapture
        Task { @MainActor [weak self] in
            guard let self else { return }
            let micSamples = (try? controller?.readAudio(meetingID: meetingID, channel: .you)) ?? []
            guard !micSamples.isEmpty else { return }
            let applied = await post.applyRoomDiarization(meetingID: meetingID, micSamples: micSamples)
            if applied {
                self.model.bumpDataRevision()
                self.model.reloadMeetings()
                self.logger.log(.inference, detail: "room mic diarization applied")
            }
        }
    }

    private func applySpeakerChange(meetingID: String, from: String, to: String, merge: Bool, rememberVoice: Bool) {
        // Finishing replaces every turn from the copy it read at its start, which would undo the name.
        guard !model.finishingMeetingIDs.contains(meetingID) else {
            showFlowBarToast("You can name speakers when the transcript is finished")
            return
        }
        guard let database else { return }
        let embedding = postMeetingDiarizer?.cachedEmbedding(meetingID: meetingID, speakerName: from)
            ?? postMeetingDiarizer?.cachedEmbedding(meetingID: meetingID, speakerName: to)
        do {
            let outcome: SpeakerRenameOutcome
            if merge {
                outcome = try SpeakerIdentificationService.mergeSpeaker(
                    meetingID: meetingID,
                    source: from,
                    into: to,
                    rememberVoice: rememberVoice,
                    embedding: embedding,
                    database: database
                )
            } else {
                outcome = try SpeakerIdentificationService.renameSpeaker(
                    meetingID: meetingID,
                    from: from,
                    to: to,
                    rememberVoice: rememberVoice,
                    embedding: embedding,
                    database: database
                )
            }
            if rememberVoice, let embedding {
                postMeetingDiarizer?.embeddingCache.store(meetingID: meetingID, speakerName: to, embedding: embedding)
            }
            if rememberVoice, !outcome.voiceprintSaved { showFlowBarToast("Name saved, but not the voice. There was no voice sample to keep.") }
            model.reloadVoiceprints()
            model.reloadMeetings()
            model.bumpDataRevision()
            logger.log(.meeting, detail: "speaker updated turns=\(outcome.updatedTurns) voiceprint=\(outcome.voiceprintSaved)")
        } catch {
            showFlowBarToast("Couldn't update speaker name")
        }
    }

    private func wireMeetingPrivateDictation() {
        hotkeyCoordinator.beginMeetingPrivateDictation = { [weak self] in
            self?.model.pendant.setPrivate(true)
            guard let self, let controller = self.meetingCapture,
                  controller.isRecording, self.model.isRecordingMeeting else { return false }
            self.dualEngine?.pauseMicForPrivateDictation()
            controller.beginPrivateDictation()
            return true
        }
        hotkeyCoordinator.endMeetingPrivateDictation = { [weak self] in
            self?.model.pendant.setPrivate(false)
            guard let self, let controller = self.meetingCapture, controller.isRecording else { return }
            controller.endPrivateDictation()
            self.dualEngine?.resumeMicAfterPrivateDictation()
        }
    }

    private func startManualMeeting() {
        guard let controller = meetingCapture, !controller.isRecording, !model.pendant.isRecording else { return }
        meetingDetector?.notifyManualRecordingStarted()
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, h:mm a"
        let title = "Manual Recording — \(formatter.string(from: Date()))"
        beginRecording(
            platform: .manual,
            title: title,
            calendarEventID: nil,
            attendeesJSON: nil
        )
    }

    func startAutoDetectedMeeting(candidate: MeetingCandidate) {
        // The detector must not keep an auto-stop for a call that is not being recorded.
        guard !model.pendant.isRecording else {
            meetingDetector?.notifyManualRecordingStarted()
            return
        }
        guard let controller = meetingCapture, !controller.isRecording else { return }
        let attendeesJSON = candidate.attendees.isEmpty
            ? nil
            : (try? JSONEncoder().encode(candidate.attendees)).flatMap { String(data: $0, encoding: .utf8) }
        let started = beginRecording(
            platform: candidate.platform,
            title: candidate.title,
            calendarEventID: candidate.calendarEventID,
            attendeesJSON: attendeesJSON
        )
        if started != nil {
            showFlowBarToast("Recording \(candidate.platform.rawValue)")
        }
    }

    @discardableResult
    private func beginRecording(
        platform: MeetingPlatform,
        title: String,
        calendarEventID: String?,
        attendeesJSON: String?
    ) -> Meeting? {
        // Nothing else starts while the pendant is connecting.
        guard let controller = meetingCapture, !controller.isRecording,
              platform == .omi || !model.pendant.isRecording else { return nil }
        do {
            let meeting = try controller.startMeeting(
                platform: platform,
                title: title,
                calendarEventID: calendarEventID,
                attendeesJSON: attendeesJSON
            )
            // A pendant meeting records the pendant only: not this Mac's microphone, not its audio.
            if controller.isRecording, platform != .omi {
                dualEngine.start()
            }
            model.reloadMeetings()
            model.selectedMeetingID = meeting.id
            if controller.isRecording {
                meetingEnded.close()
                model.isRecordingMeeting = true
                model.recordingStartedAt = Date(timeIntervalSince1970: Double(meeting.startedAt) / 1000)
                model.meetingAlert = nil
                return meeting
            } else {
                model.isRecordingMeeting = false
                model.recordingStartedAt = nil
                model.reloadMeetings()
                let message = controller.diskWarning ?? "Recording could not start."
                model.meetingAlert = message
                model.flowBarState = .error(message)
                return nil
            }
        } catch {
            model.flowBarState = .error("Couldn't start recording: \(error.localizedDescription)")
            return nil
        }
    }

    private func startOmiMeeting() {
        guard let controller = meetingCapture, !controller.isRecording, !model.pendant.isRecording else { return }
        meetingDetector?.notifyManualRecordingStarted()
        model.meetingAlert = nil
        recordPendant(into: controller) { [weak self] in
            let formatter = DateFormatter()
            formatter.dateFormat = "MMM d, h:mm a"
            let meeting = self?.beginRecording(
                platform: .omi,
                title: "Omi Recording — \(formatter.string(from: Date()))",
                calendarEventID: nil,
                attendeesJSON: nil
            )
            if meeting == nil { self?.meetingDetector?.notifyRecordingStopped() }
            return meeting
        }
    }

    private func recordPendant(into controller: MeetingCaptureController, meeting: @escaping () -> Meeting?) {
        model.pendant.record(into: controller, meeting: meeting) { [weak self] failure in
            self?.pendantFailed(failure)
        }
    }

    func pendantFailed(_ failure: OmiFailure) {
        // Only a meeting recorded from the pendant is stopped.
        let recording = meetingCapture?.isRecording == true
        let active = meetingCapture?.activeMeetingID.flatMap { id in try? meetingCapture.database.meeting(id: id) }
        let hadMeeting = recording && active?.platformValue == .omi
        if hadMeeting {
            stopActiveMeeting(reason: .userStopped, toast: nil)
        } else if !recording {
            meetingDetector?.notifyRecordingStopped()
        }
        let reason = switch failure {
        case .noAudio: "No audio from your Omi pendant. Check that it is switched on and close to this Mac."
        case .bluetoothOff: "Bluetooth is off."
        case .notAllowed: "OpenWispr is not allowed to use Bluetooth."
        case .unknownFormat: "Your Omi pendant sends audio in a format OpenWispr cannot read."
        }
        model.meetingAlert = reason + (hadMeeting ? " The recording was stopped." : " Nothing was recorded.")
        showFlowBarToast(reason)
    }

    private func stopCapture() {
        dualEngine?.stop()
        model?.pendant.stopRecording()
    }

    private func observePendant() {
        model.pendant.watch()
        Publishers.CombineLatest(model.pendant.$state, model.pendant.$audioSilent)
            .receive(on: RunLoop.main)
            .sink { [weak self] state, silent in
                guard let self else { return }
                let pendant = self.model.pendant
                let warning: String? = !pendant.isRecording || pendant.isStarting ? nil
                    : state != .connected ? "Your Omi pendant is disconnected. The recording continues and picks it up when it returns."
                    : silent ? "No audio from your Omi pendant for 10 seconds. The recording continues."
                    : nil
                // Only takes away what it put there itself.
                if warning != nil || self.model.meetingAlert == self.pendantWarning {
                    self.model.meetingAlert = warning
                }
                self.pendantWarning = warning
            }
            .store(in: &cancellables)
    }

    private func showMeetingEnded(_ id: String) {
        // The app's own window shows the meeting already.
        guard !NSApp.isActive || !mainWindow.window.isVisible || model.selectedSection != .meetings else { return }
        meetingEnded.show(meetingID: id, model: model) { [weak self] in
            // A search or filter could be hiding the meeting.
            self?.model.searchQuery = ""
            self?.model.platformFilter = nil
            self?.model.selectedMeetingID = id
            self?.showMeetingsMenu(nil)
        }
    }

    private func stopActiveMeeting(reason: MeetingCaptureStopReason, toast: String?) {
        guard let controller = meetingCapture else { return }
        stopCapture()
        let meeting = (controller.isRecording || model.isRecordingMeeting)
            ? controller.stopMeeting(reason: reason)
            : nil
        meetingDetector?.notifyRecordingStopped()
        model.isRecordingMeeting = false
        model.recordingStartedAt = nil
        model.meetingAlert = nil
        model.reloadMeetings()
        if let meeting {
            model.selectedMeetingID = meeting.id
            schedulePostMeetingDiarization(meetingID: meeting.id)
            showMeetingEnded(meeting.id)
        }
        if let toast {
            showFlowBarToast(toast)
        }
    }

    private static let microphoneSilentAlert = "Your microphone sends no sound. Check that it is not muted. The other people are still recorded."

    private func handleMeetingEvent(_ event: MeetingCaptureEvent) {
        switch event {
        case .lowDiskWarning:
            model.meetingAlert = meetingCapture?.diskWarning ?? "Low disk space"
            showFlowBarToast("Low disk space — recording stops below 100 MB")
        case .stoppedLowDisk:
            stopCapture()
            model.isRecordingMeeting = false
            model.recordingStartedAt = nil
            model.meetingAlert = meetingCapture?.diskWarning
            meetingDetector?.notifyRecordingStopped()
            model.reloadMeetings()
            model.flowBarState = .error("Recording stopped — low disk space. Transcript saved.")
            if let meetingID = meetingCapture?.activeMeetingID {
                schedulePostMeetingDiarization(meetingID: meetingID)
                showMeetingEnded(meetingID)
            }
        case .microphoneSilent:
            model.meetingAlert = Self.microphoneSilentAlert
            model.flowBarState = .error("Your microphone sends no sound. Is it muted?")
        case .microphoneHeard:
            if model.meetingAlert == Self.microphoneSilentAlert { model.meetingAlert = nil }
        case .draftTurnsTranscribed:
            // Live draft transcript text arrived: refresh the open meeting view.
            model.bumpDataRevision()
        case .interruptedForSleep:
            model.isRecordingMeeting = false
            model.recordingStartedAt = nil
            model.reloadMeetings()
            refreshLaunchPreflight()
        case .started, .draftTurnsFlushed, .privateDictationBegan, .privateDictationEnded:
            break
        }
    }

    private func handleWillSleep() {
        // A pendant that is still connecting has no meeting yet.
        if model.pendant.isStarting {
            model.pendant.stopRecording()
            meetingDetector?.notifyRecordingStopped()
        }
        guard let controller = meetingCapture, controller.isRecording else { return }
        stopCapture()
        _ = controller.handleWillSleep()
        meetingDetector?.notifyRecordingStopped()
        model.isRecordingMeeting = false
        model.recordingStartedAt = nil
        model.reloadMeetings()
        refreshLaunchPreflight()
    }

    private func handleDidWake() {
        refreshLaunchPreflight()
        if let controller = meetingCapture, case let .interrupted(meetingID) = controller.state {
            model.meetingAlert = "Recording interrupted by sleep. Choose Resume or Finish & Transcribe above."
            model.selectedMeetingID = meetingID
        }
    }

    /// Deleting the meeting that is being recorded ends its capture first.
    private func deleteMeeting(id: String) {
        if let controller = meetingCapture, controller.isRecording, controller.activeMeetingID == id {
            stopCapture()
            _ = controller.stopMeeting(reason: .userStopped)
            meetingDetector?.notifyRecordingStopped()
            model.isRecordingMeeting = false
            model.recordingStartedAt = nil
            model.meetingAlert = nil
        }
        if model.summarizingMeetingID == id { summaryTask?.cancel() }
        model.deleteMeeting(id: id)
    }

    // MARK: - Recovery actions

    private func resumeMeeting(id: String) {
        guard let controller = meetingCapture else { return }
        guard !controller.isRecording, !model.pendant.isRecording else {
            showFlowBarToast("Stop the current recording first")
            return
        }
        guard (try? controller.database.meeting(id: id))?.platformValue == .omi else {
            if resumeCapture(id: id) != nil { dualEngine?.start() }
            return
        }
        guard model.pendant.isRemembered else {
            model.meetingAlert = "Connect your Omi pendant in Settings first."
            showFlowBarToast("Connect your Omi pendant in Settings first.")
            return
        }
        meetingDetector?.notifyManualRecordingStarted()
        model.meetingAlert = nil
        // Like Record with Omi: the meeting goes on when the first audio arrives.
        recordPendant(into: controller) { [weak self] in
            // Finished or discarded while connecting.
            guard let self, self.model.recoveryBanners.contains(where: { $0.id == "orphan-\(id)" }) else { return nil }
            return self.resumeCapture(id: id)
        }
    }

    private func resumeCapture(id: String) -> Meeting? {
        do {
            let meeting = try meetingCapture.resumeInterruptedMeeting(meetingID: id)
            meetingEnded.close()
            model.recoveryBanners.removeAll { $0.id == "orphan-\(id)" }
            model.reloadMeetings()
            model.selectedMeetingID = meeting.id
            model.isRecordingMeeting = true
            model.recordingStartedAt = Date()
            model.meetingAlert = nil
            showFlowBarToast("Resumed meeting recording")
            return meeting
        } catch {
            showFlowBarToast("Couldn't resume that meeting")
            return nil
        }
    }

    func handleRecovery(_ action: RecoveryAction) {
        switch action {
        case let .finalizeMeeting(id):
            if let controller = meetingCapture, let recovered = try? controller.recoverOrphanedMeeting(meetingID: id) {
                model.recoveryBanners.removeAll { $0.id == "orphan-\(id)" }
                model.reloadMeetings()
                model.selectedMeetingID = recovered.id
                schedulePostMeetingDiarization(meetingID: recovered.id)
                showMeetingEnded(recovered.id)
                showFlowBarToast("Meeting recovered")
            } else {
                let now = EpochClock.nowMs()
                try? database?.setMeetingStatus(id: id, status: .completed, endedAt: now)
                model.recoveryBanners.removeAll { $0.id == "orphan-\(id)" }
                model.reloadMeetings()
                model.selectedMeetingID = id
            }
        case let .resumeMeeting(id):
            resumeMeeting(id: id)
        case let .discardMeeting(id):
            deleteMeeting(id: id)
        case .reverifyPermissions:
            let tcc = permissionsService.currentStatus()
            refreshLaunchPreflight()
            if tcc.isHealthy {
                _ = hotkeyCoordinator?.start()
                if hotkeyCoordinator?.isActive == true {
                    hotkeyRetryTimer?.invalidate()
                    hotkeyRetryTimer = nil
                    showFlowBarToast("Permissions are on. Dictation is ready.")
                } else {
                    startHotkeyRetryIfNeeded()
                    showFlowBarToast("Permissions are on. Starting the shortcut")
                }
            } else {
                showFlowBarToast("Some permissions are still off")
            }
        case let .openSettings(kind):
            permissionsService.openSystemSettings(for: kind)
        case .copyTCCResetHint:
            let hint = model.recoveryBanners.first { $0.kind == .tccReset }?.tccutilHint ?? ""
            guard !hint.isEmpty else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(hint, forType: .string)
            showFlowBarToast("Copied. Paste it into Terminal.")
        }
    }

    private func showFlowBarToast(_ message: String) {
        model.flowBarState = .toast(message)
    }
}
