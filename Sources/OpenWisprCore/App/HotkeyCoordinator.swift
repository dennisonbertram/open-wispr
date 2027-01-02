import AppKit
import Combine
import Foundation

/// Bridges the `CGEventTapWatchdog` + `CursorInsertionService` to the observable UI.
/// STEP-03 wires the deterministic stub string `"Test insertion"`; STEP-04 swaps
/// `dictationProvider` for the real `DictationPipeline`.
@MainActor
public final class HotkeyCoordinator {
    public let watchdog: CGEventTapWatchdog
    public let insertionService: CursorInsertionService
    private weak var model: AppModel?
    /// Text to insert, and what was heard before cleanup.
    public typealias Transcript = (text: String, raw: String)
    /// Produces the text to insert for a completed push-to-talk utterance.
    public var dictationProvider: @MainActor (Int64) async -> Transcript?
    /// Cold-start audio capture hooks wired to `DictationAudioCapture` in STEP-04.
    public var beginAudioCapture: @MainActor () -> Void = {}
    public var cancelAudioCapture: @MainActor () -> Void = {}
    /// Stops the microphone and keeps the recording for `dictationProvider`.
    public var endAudioCapture: () -> Void = {}
    /// Mid-meeting private dictation hooks (STEP-05): return `true` when a meeting
    /// is recording so the Flow Bar shows "Meeting mic paused" (D-06).
    public var beginMeetingPrivateDictation: @MainActor () -> Bool = { false }
    public var endMeetingPrivateDictation: @MainActor () -> Void = {}
    /// True from key-down until the text is inserted. Opening a window then would move the cursor's target.
    public private(set) var isDictating = false
    /// Dictations in the text field that three taps can still delete, newest last.
    private var deletable: [(text: String, app: String?, atMs: Int64)] = []
    /// Whether the newest dictation reached a text field.
    private var landed = false
    var lastTypedMs: () -> Int64 = { 0 }
    var hasClicked: (_ sinceMs: Int64) -> Bool = { since in
        let seconds = Double(EpochClock.nowMs() - since) / 1000
        return [CGEventType.leftMouseDown, .rightMouseDown].contains {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) < seconds
        }
    }
    /// Stops a recording before the buffer is full, which would lose its first words.
    private var limit: Task<Void, Never>?
    private var processingTask: Task<Void, Never>?
    /// The key is down and may still turn out to be a mere tap. When it lasts longer than a tap,
    /// this cancels what was running before it.
    private var press: Task<Void, Never>?
    /// The dictation whose text is not in place yet.
    private var writing: Task<Void, Never>?
    /// The last task that pasted. It ends when the clipboard is back.
    private var inserting: Task<Void, Never>?
    private let logger = PrivacyLogger(category: .hotkey)

    public init(
        model: AppModel,
        configuration: HotkeyConfiguration = HotkeyConfiguration(),
        insertionService: CursorInsertionService = CursorInsertionService(),
        dictationProvider: (@MainActor (Int64) async -> Transcript?)? = nil
    ) {
        self.model = model
        self.insertionService = insertionService
        self.watchdog = CGEventTapWatchdog(configuration: configuration)
        self.dictationProvider = dictationProvider ?? { _ in ("Test insertion", "Test insertion") }
        self.watchdog.onAction = { [weak self] action in
            // The main queue keeps the order; separate tasks do not promise it.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(action) } }
        }
        lastTypedMs = { [watchdog] in watchdog.lastTypedMs }
    }

    @discardableResult
    public func start() -> Bool {
        let started = watchdog.start()
        logger.log(.hotkeyState, detail: "started=\(started)")
        return started
    }

    public func stop() {
        watchdog.stop()
    }

    public func updateConfiguration(_ configuration: HotkeyConfiguration) {
        watchdog.updateConfiguration(configuration)
    }

    public var isActive: Bool {
        watchdog.isRunning && watchdog.isTapEnabled
    }

    public var configuration: HotkeyConfiguration {
        watchdog.configuration
    }

    /// Entry point for menu/menu-bar "Copy Last Dictation" actions.
    public func copyLastDictation() {
        guard let model else { return }
        // The history is the only source, so deleted text can't be copied again.
        guard let last = model.lastDictation else {
            model.flowBarState = .toast("No last dictation yet")
            return
        }
        insertionService.storeLastDictation(last)
        let copied = insertionService.copyLastDictationToPasteboard()
        model.flowBarState = copied ? .toast("Copied last dictation") : .toast("No last dictation yet")
    }

    /// Pastes an earlier dictation at the cursor, for the menu on the pill.
    public func paste(_ dictation: Dictation) {
        guard !isDictating else { return }
        processingTask?.cancel()
        processingTask = Task { await insert(dictation, saved: true) }
    }

    /// Nothing is pasted or shown while a new press is open.
    private func waitOutPress() async {
        while !Task.isCancelled, let press { await press.value }
    }

    /// The press proved to be more than a tap.
    private func closePress() {
        press?.cancel()
        press = nil
    }

    private func insert(_ dictation: Dictation, saved: Bool) async {
        // One at a time: this must not take the text of the paste before it for the user's clipboard.
        await inserting?.value
        await waitOutPress()
        guard !Task.isCancelled, let model else { return }
        inserting = processingTask // Each new task cancels the one before, so this is the running one.
        // The shortcut copies the last dictation only.
        let remedy = dictation.id == model.dictations.first?.id ? "Press ⌃⌘C to copy." : "Copy it from History."
        let restoreDelay = watchdog.configuration.pasteRestoreDelayMs
        let outcome = await insertionService.insertAtCursor(text: dictation.text, restoreDelayMs: restoreDelay) {
            // The text is in place. Restoring the clipboard afterwards needs no "Cleaning".
            model.markDictationInserted(id: dictation.id)
            self.remember(dictation.text)
            guard !Task.isCancelled else { return }
            self.writing = nil
            if self.press == nil { model.flowBarState = .idle }
        }
        await waitOutPress()
        guard !Task.isCancelled else { return }
        switch outcome {
        case .directAX, .transientPaste:
            if !saved { model.flowBarState = .error("Couldn’t save this dictation to History") }
        case .unfocusedFallback:
            switch insertionService.lastFallbackReason {
            case .secureInput:
                model.flowBarState = .toast("Pasting is blocked here. \(remedy)")
            case .permissionBlocked:
                model.flowBarState = .toast("Allow OpenWispr in \(ControlPermission.settingsName) to paste here. \(remedy)")
            case .noFocusedField, nil:
                model.flowBarState = .toast("No text field focused. Click into one, then click here to paste.")
            }
        case .largeClipboardFallback:
            model.flowBarState = .toast("Your clipboard is too large to restore. \(remedy)")
        }
        // VoiceOver announcement only after the microphone and pipeline are done.
        if case let .toast(message) = model.flowBarState, dictation.id != model.dictations.first?.id {
            AccessibilityAnnouncer.post(message)
        } else {
            AccessibilityAnnouncer.announcePostMic(outcome: outcome)
        }
    }

    private func remember(_ text: String) {
        landed = true
        deletable = deletable.suffix(19) + [(text, insertionService.frontmostBundleID, EpochClock.nowMs())]
    }

    /// Three quick taps: takes the last dictation out of the text field. It stays in the history.
    private func deleteLast() async {
        await inserting?.value // The clipboard must be back first.
        await waitOutPress()
        guard !Task.isCancelled, let model else { return }
        // The one before it is not what the user means.
        guard landed || deletable.isEmpty else {
            model.flowBarState = .toast("The last dictation was not inserted")
            return
        }
        // Undo would take back whatever the user did since.
        func isUntouched(_ last: (text: String, app: String?, atMs: Int64)) -> Bool {
            lastTypedMs() <= last.atMs && !hasClicked(last.atMs) && insertionService.frontmostBundleID == last.app
        }
        guard let last = deletable.popLast(), isUntouched(last) else {
            deletable = []
            model.flowBarState = .toast("Tap three times right after dictating to delete it")
            return
        }
        let deleted = await insertionService.deleteInserted(last.text) { isUntouched(last) }
        if !deleted { deletable = [] }
        await waitOutPress()
        guard !Task.isCancelled else { return }
        model.flowBarState = .toast(deleted ? "Deleted. It is still in History." : "Couldn’t delete it here")
    }

    // MARK: - Action handling

    private var toldBlockedAt = Date.distantPast

    private func handle(_ action: HotkeyAction) {
        guard let model else { return }
        switch action {
        case let .startDictation(trigger):
            isDictating = true
            closePress()
            let older = processingTask
            let tapMs = watchdog.configuration.shortTapThresholdMs
            press = Task {
                try? await Task.sleep(for: .milliseconds(tapMs))
                if !Task.isCancelled { older?.cancel() }
            }
            limit?.cancel()
            limit = Task { [weak self] in
                try? await Task.sleep(for: .seconds(DictationAudioCapture.bufferCapacitySeconds - 10))
                if !Task.isCancelled { self?.watchdog.finishDictation() }
            }
            logger.log(.hotkeyState, detail: "start \(trigger.rawValue)")
            // Capture begins immediately, before the ANE model wakes (REQ-004).
            let privateDuringMeeting = beginMeetingPrivateDictation()
            beginAudioCapture()
            model.flowBarState = privateDuringMeeting ? .midMeetingPaused : .listening

        case let .stopDictation(heldMs):
            closePress()
            limit?.cancel()
            landed = false
            // Before the task below: a quick second press must find the microphone free.
            endAudioCapture()
            endMeetingPrivateDictation()
            logger.log(.hotkeyState, detail: "stop heldMs=\(heldMs)")
            model.flowBarState = .processing
            let spokenAt = EpochClock.nowMs()
            processingTask?.cancel()
            processingTask = Task { @MainActor [weak self] in
                guard let self else { return }
                // A cancelled task was replaced by a newer dictation, which owns the flag now.
                defer {
                    if !Task.isCancelled {
                        self.isDictating = false
                        self.writing = nil
                    }
                }
                let transcript = await self.dictationProvider(heldMs)
                // Save before the cancellation check: starting another dictation
                // cancels this one, and its text would otherwise be lost.
                var saved = true
                // It counts as not inserted until the paste goes through.
                let dictation = transcript.flatMap { transcript in
                    transcript.text.isEmpty ? nil : Dictation(
                        text: transcript.text, createdAt: spokenAt, wasInserted: false, rawText: transcript.raw
                    )
                }
                if let dictation { saved = model.recordDictation(dictation) }
                await self.waitOutPress()
                guard !Task.isCancelled else { return }
                guard let dictation else {
                    model.flowBarState = .toast("Didn’t catch that. Try again.")
                    AccessibilityAnnouncer.post("No speech detected.")
                    return
                }
                await self.insert(dictation, saved: saved)
            }
            writing = processingTask

        case let .shortTapIgnored(heldMs):
            closePress()
            // A tap leaves the dictation before it to be written.
            let stillWriting = writing?.isCancelled == false
            isDictating = stillWriting
            limit?.cancel()
            endMeetingPrivateDictation()
            cancelAudioCapture()
            logger.log(.hotkeyState, detail: "shortTap heldMs=\(heldMs)")
            model.flowBarState = stillWriting ? .processing : .toast("Hold the key to speak, or tap it twice")

        case .blockedBySecureInput:
            // Not over a dictation that is still being written, and not at every press while a password is typed.
            guard !isDictating, Date().timeIntervalSince(toldBlockedAt) > 20 else { return }
            toldBlockedAt = Date()
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            let name = (session?["kCGSSessionSecureInputPID"] as? pid_t).flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }
            model.flowBarState = .toast("\(name ?? "Another app") is blocking the dictation key, as password fields do. Click another field.")

        case let .cancelDictation(reason):
            isDictating = false
            closePress()
            limit?.cancel()
            processingTask?.cancel()
            cancelAudioCapture()
            endMeetingPrivateDictation()
            logger.log(.hotkeyState, detail: "cancel \(reason.rawValue)")
            model.flowBarState = .idle

        case .copyLastDictation:
            copyLastDictation()

        case .deleteLastDictation:
            isDictating = false
            closePress()
            limit?.cancel()
            cancelAudioCapture()
            endMeetingPrivateDictation()
            logger.log(.hotkeyState, detail: "delete last")
            model.flowBarState = .idle
            processingTask?.cancel()
            processingTask = Task { await deleteLast() }
        }
    }
}
