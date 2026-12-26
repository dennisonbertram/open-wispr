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
    private let callbackQueue = DispatchQueue(label: "com.openwispr.hotkey.callback", qos: .userInteractive)
    private let startSemaphore = DispatchSemaphore(value: 0)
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
        state.withLock { $0.processor.updateConfiguration(configuration) }
    }

    /// Starts the event tap. Returns `true` when the tap was created and enabled.
    @MainActor
    @discardableResult
    public func start() -> Bool {
        if isRunning { return true }
        running.withLock { $0 = true }
        let thread = Thread { [weak self] in
            self?.runTapThread()
        }
        thread.name = "com.openwispr.hotkey.tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        let created = startSemaphore.wait(timeout: .now() + 1.5) == .success
        if !created || !isTapEnabled {
            running.withLock { $0 = false }
            return false
        }
        return true
    }

    @MainActor
    public func stop() {
        running.withLock { $0 = false }
        let snapshot: StopSnapshot = state.withLock { s in
            let value = StopSnapshot(
                runLoop: s.resources.runLoop,
                tap: s.resources.tapPort,
                lockObservers: s.resources.screenLockObservers,
                wsObservers: s.resources.workspaceObservers
            )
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

    private func runTapThread() {
        let mask: CGEventMask =
            (CGEventMask(1) << CGEventMask(CGEventType.flagsChanged.rawValue))
            | (CGEventMask(1) << CGEventMask(CGEventType.keyDown.rawValue))
            | (CGEventMask(1) << CGEventMask(CGEventType.keyUp.rawValue))
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: Self.tapCallback,
            userInfo: userInfo
        ) else {
            running.withLock { $0 = false }
            startSemaphore.signal()
            return
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            running.withLock { $0 = false }
            startSemaphore.signal()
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
        startSemaphore.signal()
        CFRunLoopRun()

        // Cleanup after the run loop is stopped.
        CGEvent.tapEnable(tap: tap, enable: false)
        CFRunLoopRemoveSource(runLoop, source, .commonModes)
        CFMachPortInvalidate(tap)
        state.withLock { s in
            s.resources.enabled = false
            s.resources.tapPort = nil
            s.resources.runLoop = nil
            s.resources.source = nil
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
        let actions: [HotkeyAction] = state.withLock { s in
            s.processor.cancel(reason: reason, atMs: EpochClock.nowMs())
        }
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
        let flags = event.flags
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let isRepeat = type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let secure = (type == .flagsChanged || type == .keyDown || type == .keyUp) && IsSecureEventInputEnabled()
        let nowMs = EpochClock.nowMs()

        let dispatch: HotkeyDispatch = state.withLock { s in
            s.processor.process(
                type: type,
                flags: flags,
                keyCode: keyCode,
                isRepeat: isRepeat,
                atMs: nowMs,
                secureInputEnabled: secure
            )
        }

        if dispatch.shouldReenableTap {
            let tap: CFMachPort? = state.withLock { UncheckedSendable($0.resources.tapPort) }.value
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
                state.withLock { $0.resources.enabled = true }
                logger.log(.hotkeyState, detail: "eventTapReenabled")
            }
        }

        if !dispatch.actions.isEmpty {
            callbackQueue.async { [weak self] in
                guard let self else { return }
                for action in dispatch.actions {
                    self.onAction?(action)
                }
            }
        }
        return dispatch.consumeEvent ? nil : Unmanaged.passUnretained(event)
    }
}
