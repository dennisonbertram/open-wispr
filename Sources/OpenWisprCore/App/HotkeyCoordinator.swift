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
    /// Produces the text to insert for a completed push-to-talk utterance.
    public var dictationProvider: @MainActor (Int64) async -> String?
    /// Cold-start audio capture hooks wired to `DictationAudioCapture` in STEP-04.
    public var beginAudioCapture: @MainActor () -> Void = {}
    public var cancelAudioCapture: @MainActor () -> Void = {}
    /// Mid-meeting private dictation hooks (STEP-05): return `true` when a meeting
    /// is recording so the Flow Bar shows "Meeting mic paused" (D-06).
    public var beginMeetingPrivateDictation: @MainActor () -> Bool = { false }
    public var endMeetingPrivateDictation: @MainActor () -> Void = {}
    private var processingTask: Task<Void, Never>?
    private let logger = PrivacyLogger(category: .hotkey)

    public init(
        model: AppModel,
        configuration: HotkeyConfiguration = HotkeyConfiguration(),
        insertionService: CursorInsertionService = CursorInsertionService(),
        dictationProvider: (@MainActor (Int64) async -> String?)? = nil
    ) {
        self.model = model
        self.insertionService = insertionService
        self.watchdog = CGEventTapWatchdog(configuration: configuration)
        self.dictationProvider = dictationProvider ?? { _ in "Test insertion" }
        self.watchdog.onAction = { [weak self] action in
            Task { @MainActor [weak self] in
                self?.handle(action)
            }
        }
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
        if insertionService.lastDictationText == nil, let last = model.lastDictation {
            insertionService.storeLastDictation(last)
        }
        let copied = insertionService.copyLastDictationToPasteboard()
        model.flowBarState = copied ? .toast("Copied last dictation") : .toast("No last dictation yet")
    }

    // MARK: - Action handling

    private func handle(_ action: HotkeyAction) {
        guard let model else { return }
        switch action {
        case let .startDictation(trigger):
            processingTask?.cancel()
            logger.log(.hotkeyState, detail: "start \(trigger.rawValue)")
            // Capture begins immediately, before the ANE model wakes (REQ-004).
            let privateDuringMeeting = beginMeetingPrivateDictation()
            beginAudioCapture()
            model.flowBarState = privateDuringMeeting ? .midMeetingPaused : .listening(levels: [])

        case let .stopDictation(heldMs):
            endMeetingPrivateDictation()
            logger.log(.hotkeyState, detail: "stop heldMs=\(heldMs)")
            model.flowBarState = .processing
            processingTask?.cancel()
            processingTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let text = await self.dictationProvider(heldMs)
                // Save before the cancellation check: starting another dictation
                // cancels this one, and its text would otherwise be lost.
                if let text, !text.isEmpty { model.recordDictation(text) }
                guard !Task.isCancelled else { return }
                guard let text, !text.isEmpty else {
                    model.flowBarState = .toast("Didn't catch that — hold fn and speak")
                    AccessibilityAnnouncer.post("No speech detected.")
                    return
                }
                let restoreDelay = self.watchdog.configuration.pasteRestoreDelayMs
                let outcome = await self.insertionService.insertAtCursor(text: text, restoreDelayMs: restoreDelay)
                guard !Task.isCancelled else { return }
                model.setLastDictation(text)
                switch outcome {
                case .directAX, .transientPaste:
                    model.flowBarState = .idle
                case .unfocusedFallback:
                    if self.insertionService.lastFallbackReason == .secureInput {
                        model.flowBarState = .toast("Secure input is active — press ⌃⌘C to copy")
                    } else {
                        model.flowBarState = .toast("No text field focused — press ⌃⌘C to copy")
                    }
                case .largeClipboardFallback:
                    model.flowBarState = .toast("Clipboard too large to preserve — press ⌃⌘C to copy")
                }
                // VoiceOver announcement only after the microphone and pipeline are done.
                AccessibilityAnnouncer.announcePostMic(outcome: outcome)
            }

        case let .shortTapIgnored(heldMs):
            endMeetingPrivateDictation()
            cancelAudioCapture()
            logger.log(.hotkeyState, detail: "shortTap heldMs=\(heldMs)")
            model.flowBarState = .toast("Hold fn while speaking")

        case let .cancelDictation(reason):
            processingTask?.cancel()
            cancelAudioCapture()
            endMeetingPrivateDictation()
            logger.log(.hotkeyState, detail: "cancel \(reason.rawValue)")
            model.flowBarState = .idle

        case .copyLastDictation:
            copyLastDictation()
        }
    }
}
