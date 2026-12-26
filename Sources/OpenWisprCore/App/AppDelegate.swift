import AppKit
import Combine
import SwiftUI

/// AppKit lifecycle owner: opens the database, builds the shell (Flow Bar, menu bar,
/// main window), wires `AppActions`, and runs the launch preflight (TCC + WAL recovery).
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var database: DatabaseManager?
    private(set) public var model: AppModel!
    private var actions = AppActions()
    private var flowBar: FlowBarController!
    private var menuBar: MenuBarController!
    private var mainWindow: MainWindowController!
    private var hotkeyCoordinator: HotkeyCoordinator!
    private var dictationAudioCapture: DictationAudioCapture!
    private var dictationPipeline: DictationPipeline!
    private var parakeetTranscriber: FluidAudioParakeetTranscriber!
    private var qwenCleaner: MLXQwenCleaner?
    private var cancellables = Set<AnyCancellable>()

    // STEP-02: onboarding & launch preflight
    private let permissionsService: SystemPermissionsService = SystemPermissionsService()
    private var onboardingModel: OnboardingFlowModel?
    private var onboardingWindow: NSWindow?
    private let logger = PrivacyLogger(category: .app)

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)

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

        flowBar = FlowBarController(initialState: .idle)
        menuBar = MenuBarController(model: model, actions: actions)
        mainWindow = MainWindowController(model: model, actions: actions)
        AppMenu.install(target: self)

        // Keep the Flow Bar in sync with model state.
        model.$flowBarState
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                self?.flowBar.render(state)
            }
            .store(in: &cancellables)
        flowBar.onAutoDismiss = { [weak self] in
            self?.model.flowBarState = .idle
        }
        flowBar.render(model.flowBarState)

        logger.log(.appLaunched, detail: "schema v\(openedDatabase?.appliedSchemaVersion ?? 0)")

        // STEP-03/04: global fn / dual-key hotkey watchdog + clipboard-safe insertion + local ML pipeline.
        configureDictationPipeline(database: openedDatabase)
        hotkeyCoordinator = HotkeyCoordinator(model: model)
        wireDictation()

        // Launch preflight (REQ-018) & first-run onboarding (REQ-001).
        refreshLaunchPreflight()
        mainWindow.show()
        if !OnboardingStateStore().isComplete {
            showOnboarding()
        } else {
            hotkeyCoordinator.start()
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        mainWindow?.show()
        return true
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationWillTerminate(_ notification: Notification) {
        hotkeyCoordinator?.stop()
        menuBar?.invalidate()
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
        if onboardingComplete {
            model.tccHealth = tcc.brokenPermissions.isEmpty
                ? .ok
                : .reset(affected: tcc.brokenPermissions.map(\.title))
        } else {
            model.tccHealth = .unknown
            // On a fresh install, first-run onboarding owns TCC guidance; only orphan banners show.
            model.recoveryBanners.removeAll { $0.kind == .tccReset }
        }
        if !model.recoveryBanners.isEmpty {
            PrivacyLogger(category: .app).log(.recoveryBannerShown, detail: "count=\(model.recoveryBanners.count)")
        }
    }

    public func showOnboarding() {
        if let window = onboardingWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            onboardingModel?.refreshPermissions()
            return
        }
        let flowModel = OnboardingFlowModel()
        onboardingModel = flowModel
        let rootView = OnboardingView(model: flowModel) { [weak self] in
            self?.onboardingFinished()
        }
        let controller = NSHostingController(rootView: rootView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Open Wispr Setup"
        window.minSize = NSSize(width: 680, height: 620)
        window.appearance = NSAppearance(named: .aqua)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.center()
        onboardingWindow = window
        model.onboardingPresented = true
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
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
        dictationPipeline = DictationPipeline(
            transcriber: transcriber,
            cleaner: cleaner,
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
            self?.logger.log(.audioEngine, detail: "ptt capture started")
        }
        hotkeyCoordinator.cancelAudioCapture = {
            capture.cancel()
        }
        hotkeyCoordinator.dictationProvider = { [weak self] heldMs in
            guard let self else { return nil }
            let samples = capture.stopAndDrain()
            self.logger.log(.audioEngine, detail: "ptt drained samples=\(samples.count) heldMs=\(heldMs)")
            guard !samples.isEmpty else { return nil }
            let rawOnly = UserDefaults.standard.bool(forKey: "com.openwispr.rawASROnly")
            let modelReady = await transcriber.isModelLoaded()
            if !rawOnly, !modelReady {
                self.model.flowBarState = .warming
            }
            do {
                let result = try await pipeline.process(samples: samples, rawOnly: rawOnly)
                self.model.flowBarState = .processing
                self.logger.log(.inference, detail: "dictation llm=\(result.usedLLM) fallback=\(result.guardrailFallback)")
                // Qwen idles unload themselves after 15 minutes; give the scheduler a nudge.
                await qwen?.unloadIfIdle()
                return result.cleanedText
            } catch {
                self.logger.log(.inference, detail: "dictation pipeline failed")
                return nil
            }
        }
    }

    private func onboardingFinished() {
        if let onboarding = onboardingModel {
            // Apply the onboarding keyboard choice to the live hotkey configuration.
            let primary = Self.mapPTTKey(onboarding.primaryPTTKey)
            let secondary = Self.mapPTTKey(onboarding.externalKeyboardFallback)
            hotkeyCoordinator.updateConfiguration(
                HotkeyConfiguration(
                    activationMode: .hold,
                    primaryKey: primary,
                    secondaryKey: secondary,
                    pasteRestoreDelayMs: HotkeyConfiguration.defaultRestoreDelayMs
                )
            )
            if onboarding.rawASRRecommended {
                UserDefaults.standard.set(true, forKey: "com.openwispr.rawASROnly")
            }
        }
        onboardingWindow?.close()
        onboardingWindow = nil
        onboardingModel = nil
        model.onboardingPresented = false
        refreshLaunchPreflight()
        hotkeyCoordinator.start()
        mainWindow.show()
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

    private func makeActions() -> AppActions {
        var actions = AppActions()
        actions.startRecording = { [weak self] in
            guard let self, let model = self.model else { return }
            _ = model.startManualRecording()
        }
        actions.stopRecording = { [weak self] in
            self?.model?.stopRecording()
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
            self?.model?.deleteMeeting(id: id)
        }
        actions.requestSearchFocus = { [weak self] in
            self?.model?.requestSearchFocus()
        }
        actions.handleRecoveryAction = { [weak self] action in
            self?.handleRecovery(action)
        }
        return actions
    }

    private func handleRecovery(_ action: RecoveryAction) {
        switch action {
        case let .finalizeMeeting(id):
            // STEP-05 upgrades this with CAF chunk re-transcription; status/endedAt are
            // recovered immediately so the meeting is never lost.
            let now = EpochClock.nowMs()
            let turns = (try? database?.turns(meetingID: id)) ?? []
            let lastTurnEnd = turns.map(\.endMs).max() ?? 0
            let meeting = try? database?.meeting(id: id)
            let endedAt = max(now, (meeting?.startedAt ?? now) + lastTurnEnd)
            try? database?.setMeetingStatus(id: id, status: .completed, endedAt: endedAt)
            model.recoveryBanners.removeAll { $0.id == "orphan-\(id)" }
            model.reloadMeetings()
            model.selectedMeetingID = id
            showFlowBarToast("Meeting recovered — transcript kept locally")
        case let .discardMeeting(id):
            model.deleteMeeting(id: id)
        case .reverifyPermissions:
            refreshLaunchPreflight()
            showFlowBarToast(model.tccHealth.isHealthy ? "Permissions OK — fn dictation ready" : "Permissions still missing — follow the banner steps")
        case let .openSettings(kind):
            permissionsService.openSystemSettings(for: kind)
        case .copyTCCResetHint:
            let hint = model.recoveryBanners.first { $0.kind == .tccReset }?.tccutilHint ?? ""
            guard !hint.isEmpty else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(hint, forType: .string)
            showFlowBarToast("Copied tccutil reset command")
        }
    }

    private func showFlowBarToast(_ message: String) {
        model.flowBarState = .toast(message)
    }
}
