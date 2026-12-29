import AppKit
import Carbon
import CoreGraphics
import Foundation
import os

/// Lock-free `.defaultTap` `CGEventTap` watchdog on a dedicated high-priority
/// `CFRunLoop` thread (`REQ-003`, `TEST-005`).
///
/// * Watches `fn` (`maskSecondaryFn`), Right ⌘, Right ⌥, `F13–F19`, and global `⌃⌘C`.
/// * Re-enables the tap immediately on `kCGEventTapDisabledByTimeout` /
///   `kCGEventTapDisabledByUserInput` and cancels any in-flight dictation.
/// * Cancels cleanly on screen lock, fast-user-switch, and secure event input.
public final class CGEventTapWatchdog: @unchecked Sendable {
    private final class TapResources: @unchecked Sendable {
        var tapPort: CFMachPort?
        var runLoop: CFRunLoop?
        var source: CFRunLoopSource?
        var enabled = false
        var creationCount = 0
        var screenLockObservers: [NSObjectProtocol] = []
        var workspaceObservers: [NSObjectProtocol] = []
    }

    private struct UncheckedSendable<T>: @unchecked Sendable {
        let value: T

        init(_ value: T) {
            self.value = value
        }
    }

    private final class StopSnapshot: @unchecked Sendable {
        let runLoop: CFRunLoop?
        let tap: CFMachPort?
        let lockObservers: [NSObjectProtocol]
        let wsObservers: [NSObjectProtocol]

        init(runLoop: CFRunLoop?, tap: CFMachPort?, lockObservers: [NSObjectProtocol], wsObservers: [NSObjectProtocol]) {
            self.runLoop = runLoop
            self.tap = tap
            self.lockObservers = lockObservers
            self.wsObservers = wsObservers
        }
    }

    private struct State: Sendable {
        var processor: HotkeyEventProcessor
        let resources = TapResources()
    }

    private let state: OSAllocatedUnfairLock<State>
    private let running = OSAllocatedUnfairLock<Bool>(initialState: false)
    private let generation = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    private let callbackQueue = DispatchQueue(label: "com.openwispr.hotkey.callback", qos: .userInteractive)
    private let logger = PrivacyLogger(category: .hotkey)

    /// Invoked on a dedicated serial queue for every emitted `HotkeyAction`.
    public var onAction: (@Sendable (HotkeyAction) -> Void)?

    public init(configuration: HotkeyConfiguration = HotkeyConfiguration()) {
        self.state = OSAllocatedUnfairLock(
            initialState: State(processor: HotkeyEventProcessor(configuration: configuration))
        )
    }

    public var isRunning: Bool { running.withLock { $0 } }
    public var isTapEnabled: Bool { state.withLock { $0.resources.enabled } }
    public var tapCreationCount: Int { state.withLock { $0.resources.creationCount } }

    public var configuration: HotkeyConfiguration {
        state.withLock { $0.processor.stateMachine.configuration }
    }

    public func updateConfiguration(_ configuration: HotkeyConfiguration) {
        state.withLock { send($0.processor.updateConfiguration(configuration)) }
    }

    /// Starts the event tap. Returns `true` when the tap was created and enabled.
    @MainActor
    @discardableResult
    public func start() -> Bool {
        if isRunning && isTapEnabled { return true }
        if isRunning { stop() }
        let token = generation.withLock { value -> UInt64 in
            value += 1
            return value
        }
        running.withLock { $0 = true }
        let startSemaphore = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            self?.runTapThread(semaphore: startSemaphore, token: token)
        }
        thread.name = "com.openwispr.hotkey.tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        let created = startSemaphore.wait(timeout: .now() + 1.5) == .success
        if !created || !isTapEnabled {
            let stillCurrent = generation.withLock { value -> Bool in
                guard value == token else { return false }
                value += 1
                return true
            }
            if stillCurrent { running.withLock { $0 = false } }
            return false
        }
        return true
    }

    @MainActor
    public func stop() {
        generation.withLock { $0 += 1 }
        running.withLock { $0 = false }
        let snapshot: StopSnapshot = state.withLock { s in
            let value = StopSnapshot(
                runLoop: s.resources.runLoop,
                tap: s.resources.tapPort,
                lockObservers: s.resources.screenLockObservers,
                wsObservers: s.resources.workspaceObservers
            )
            s.resources.enabled = false
            s.resources.screenLockObservers.removeAll()
            s.resources.workspaceObservers.removeAll()
            return value
        }
        for observer in snapshot.lockObservers {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        for observer in snapshot.wsObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        if let tap = snapshot.tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let runLoop = snapshot.runLoop {
            CFRunLoopStop(runLoop)
        }
    }

    // MARK: - Tap thread

    private func runTapThread(semaphore: DispatchSemaphore, token: UInt64) {
        func isCurrent() -> Bool { generation.withLock { $0 == token } }
        guard isCurrent() else {
            semaphore.signal()
            return
        }
        let mask: CGEventMask =
            (CGEventMask(1) << CGEventMask(CGEventType.flagsChanged.rawValue))
            | (CGEventMask(1) << CGEventMask(CGEventType.keyDown.rawValue))
            | (CGEventMask(1) << CGEventMask(CGEventType.keyUp.rawValue))
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            // Listen-only taps receive keyboard events with Input Monitoring alone and
            // are never able to swallow or modify user input. Active taps require an
            // extra trust path and were not delivered when launched by LaunchServices.
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: Self.tapCallback,
            userInfo: userInfo
        ) else {
            if isCurrent() { running.withLock { $0 = false } }
            semaphore.signal()
            return
        }
        guard isCurrent() else {
            CFMachPortInvalidate(tap)
            semaphore.signal()
            return
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            if isCurrent() { running.withLock { $0 = false } }
            semaphore.signal()
            return
        }
        let runLoop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(runLoop, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        let boxedTap = UncheckedSendable(tap)
        let boxedRunLoop = UncheckedSendable(runLoop)
        let boxedSource = UncheckedSendable(source)
        state.withLock { s in
            s.resources.tapPort = boxedTap.value
            s.resources.runLoop = boxedRunLoop.value
            s.resources.source = boxedSource.value
            s.resources.enabled = true
            s.resources.creationCount += 1
        }
        installScreenLockObservers()
        logger.log(.hotkeyState, detail: "eventTapStarted")
        semaphore.signal()
        CFRunLoopRun()

        // Cleanup after the run loop is stopped. Only clear shared state if this
        // tap still owns the current generation (a restart may already own it).
        CGEvent.tapEnable(tap: tap, enable: false)
        CFRunLoopRemoveSource(runLoop, source, .commonModes)
        CFMachPortInvalidate(tap)
        if isCurrent() {
            state.withLock { s in
                s.resources.enabled = false
                s.resources.tapPort = nil
                s.resources.runLoop = nil
                s.resources.source = nil
            }
            running.withLock { $0 = false }
        }
    }

    private func installScreenLockObservers() {
        let center = DistributedNotificationCenter.default()
        let lockToken = center.addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleEnvironmentCancel(reason: .screenLocked)
        }
        let saverToken = center.addObserver(
            forName: NSNotification.Name("com.apple.screenSaverDidStart"),
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleEnvironmentCancel(reason: .screenLocked)
        }
        let boxedTokens = UncheckedSendable([lockToken, saverToken])
        state.withLock { s in
            s.resources.screenLockObservers.append(contentsOf: boxedTokens.value)
        }

        Task { @MainActor [weak self] in
            guard let self, self.isRunning else { return }
            let token = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.sessionDidResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.handleEnvironmentCancel(reason: .screenLocked)
            }
            let boxed = UncheckedSendable(token)
            self.state.withLock { s in
                s.resources.workspaceObservers.append(boxed.value)
            }
        }
    }

    private func handleEnvironmentCancel(reason: HotkeyCancelReason) {
        state.withLock { send($0.processor.cancel(reason: reason, atMs: EpochClock.nowMs())) }
    }

    /// Ends the recording as if the key had been released.
    public func finishDictation() {
        state.withLock { send($0.processor.stop(atMs: EpochClock.nowMs())) }
    }

    /// When the user last pressed a key other than the push-to-talk keys.
    public var lastTypedMs: Int64 { state.withLock { $0.processor.stateMachine.lastTypedMs } }

    /// Call it inside the lock, so that actions arrive in the order in which the state changed.
    private func send(_ actions: [HotkeyAction]) {
        guard !actions.isEmpty else { return }
        callbackQueue.async { [weak self] in
            guard let self else { return }
            for action in actions {
                self.onAction?(action)
            }
        }
    }

    // MARK: - Callback

    private static let tapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let watchdog = Unmanaged<CGEventTapWatchdog>.fromOpaque(userInfo).takeUnretainedValue()
        return watchdog.handleTap(type: type, event: event)
    }

    private func handleTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // The app's own ⌘V, ⌘Z and Delete are not the user typing.
        if event.getIntegerValueField(.eventSourceUserData) == CursorInsertionDefaults.eventMark {
            return Unmanaged.passUnretained(event)
        }
        let flags = event.flags
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let isRepeat = type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let secure = (type == .flagsChanged || type == .keyDown || type == .keyUp) && IsSecureEventInputEnabled()
        let nowMs = EpochClock.nowMs()

        let dispatch: HotkeyDispatch = state.withLock { s in
            let dispatch = s.processor.process(
                type: type,
                flags: flags,
                keyCode: keyCode,
                isRepeat: isRepeat,
                atMs: nowMs,
                secureInputEnabled: secure
            )
            send(dispatch.actions)
            return dispatch
        }

        if dispatch.shouldReenableTap {
            let tap: CFMachPort? = state.withLock { UncheckedSendable($0.resources.tapPort) }.value
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
                state.withLock { $0.resources.enabled = true }
                logger.log(.hotkeyState, detail: "eventTapReenabled")
            }
        }

        return dispatch.consumeEvent ? nil : Unmanaged.passUnretained(event)
    }
}
