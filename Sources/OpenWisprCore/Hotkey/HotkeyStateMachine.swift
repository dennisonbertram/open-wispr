import CoreGraphics
import Foundation

/// Pure Hold/Toggle state machine for push-to-talk (REQ-003).
///
/// Holding the key, a second quick tap keeps the microphone on until the next press.
/// In both modes a third quick tap deletes the last dictation.
public struct HotkeyStateMachine: Sendable {
    public private(set) var configuration: HotkeyConfiguration
    public private(set) var isCapturing: Bool = false
    private var activeKey: PTTKey?
    private var startedAtMs: Int64 = 0
    /// When the last quick tap ended, while another one may still follow it.
    private var tappedAtMs: Int64?
    /// The key went down shortly after a quick tap.
    private var isSecondTap = false
    /// Listening without the key held.
    private var isLocked = false
    /// The key went down for the third time. Only letting go quickly makes it a tap.
    private var thirdTapAtMs: Int64?
    /// Another key was pressed while the key was down, so it was used as a modifier.
    private var isSpoiled = false
    /// When the user last pressed any other key.
    public private(set) var lastTypedMs: Int64 = 0

    public init(configuration: HotkeyConfiguration = HotkeyConfiguration()) {
        self.configuration = configuration
    }

    private func isConfigured(_ key: PTTKey) -> Bool {
        configuration.configuredKeys.contains(key)
    }

    public mutating func updateConfiguration(_ configuration: HotkeyConfiguration) -> [HotkeyAction] {
        let keyIsGone = activeKey.map { !configuration.configuredKeys.contains($0) } ?? false
        let actions = keyIsGone || configuration.activationMode != self.configuration.activationMode
            ? cancel(reason: .userCancel, atMs: 0) : []
        self.configuration = configuration
        return actions
    }

    private mutating func finish() {
        isCapturing = false
        activeKey = nil
        isLocked = false
        isSecondTap = false
        tappedAtMs = nil
        thirdTapAtMs = nil
    }

    private func followsTap(_ atMs: Int64) -> Bool {
        tappedAtMs.map { Self.isQuick(from: $0, to: atMs) } ?? false
    }

    /// The clock can be set back. Such a time is not quick.
    private static func isQuick(from start: Int64, to end: Int64, within limit: Int64 = HotkeyConfiguration.tapGapMs) -> Bool {
        start <= end && end - start <= limit
    }

    /// Any other key. fn+Delete or Right ⌘+C pressed twice are not two taps.
    public mutating func handleOtherKey(atMs: Int64) {
        lastTypedMs = atMs
        tappedAtMs = nil
        isSecondTap = false
        isSpoiled = true
    }

    /// Ends the recording as if the key had been released.
    public mutating func stop(atMs: Int64) -> [HotkeyAction] {
        guard isCapturing else { return [] }
        let held = max(0, atMs - startedAtMs)
        finish()
        return [.stopDictation(heldMs: held)]
    }

    public mutating func handleKeyDown(_ key: PTTKey, atMs: Int64) -> [HotkeyAction] {
        guard isConfigured(key) else { return [] }
        isSpoiled = false
        switch configuration.activationMode {
        case .hold:
            if isLocked {
                guard thirdTapAtMs == nil else { return [] }
                guard followsTap(atMs) else { return stop(atMs: atMs) }
                thirdTapAtMs = atMs
                activeKey = key
                return []
            }
            // Ignore key repeats and the secondary key while already capturing.
            guard !isCapturing else { return [] }
            isSecondTap = followsTap(atMs)
            isCapturing = true
            activeKey = key
            startedAtMs = atMs
            return [.startDictation(trigger: key)]
        case .toggle:
            if isCapturing {
                // Too quick to have said anything, so it is a second tap.
                guard Self.isQuick(from: startedAtMs, to: atMs) else { return stop(atMs: atMs) }
                finish()
                tappedAtMs = atMs
                return [.cancelDictation(reason: .userCancel)]
            }
            if followsTap(atMs) {
                tappedAtMs = nil
                thirdTapAtMs = atMs
                return []
            }
            // Left over when macOS never reported the release of a third tap.
            thirdTapAtMs = nil
            isCapturing = true
            activeKey = key
            startedAtMs = atMs
            return [.startDictation(trigger: key)]
        }
    }

    public mutating func handleKeyUp(_ key: PTTKey, atMs: Int64) -> [HotkeyAction] {
        guard isConfigured(key) else { return [] }
        if let pressedAtMs = thirdTapAtMs, activeKey == nil || activeKey == key {
            guard !isSpoiled, Self.isQuick(from: pressedAtMs, to: atMs, within: configuration.shortTapThresholdMs - 1) else {
                thirdTapAtMs = nil
                return stop(atMs: atMs)
            }
            finish()
            return [.deleteLastDictation]
        }
        guard configuration.activationMode == .hold else { return [] }
        guard isCapturing, !isLocked, activeKey == key else { return [] }
        let held = max(0, atMs - startedAtMs)
        guard Self.isQuick(from: startedAtMs, to: atMs, within: configuration.shortTapThresholdMs - 1) else { return stop(atMs: atMs) }
        if isSecondTap {
            isLocked = true
            tappedAtMs = atMs
            return []
        }
        finish()
        if !isSpoiled { tappedAtMs = atMs }
        return [.shortTapIgnored(heldMs: held)]
    }

    public mutating func handleCopyLastDictation(atMs: Int64) -> [HotkeyAction] {
        guard configuration.copyLastShortcutEnabled else { return [] }
        return [.copyLastDictation]
    }

    public mutating func cancel(reason: HotkeyCancelReason, atMs: Int64) -> [HotkeyAction] {
        guard isCapturing else { return [] }
        finish()
        return [.cancelDictation(reason: reason)]
    }
}

/// Tracks modifier state transitions from `flagsChanged` events (fn, Right ⌘, Right ⌥).
public struct HotkeyModifierTracker: Sendable {
    /// Device-specific right-side flags (NX_DEVICERCMDKEYMASK / NX_DEVICERALTKEYMASK)
    /// so a held left ⌘/⌥ never keeps the right key "stuck" down.
    private static let rightCommandDeviceFlag = CGEventFlags(rawValue: 0x0000_0010)
    private static let rightOptionDeviceFlag = CGEventFlags(rawValue: 0x0000_0040)

    private var fnWasDown = false
    private var rightCommandWasDown = false
    private var rightOptionWasDown = false

    public init() {}

    /// Clears tracked modifier state, e.g. after the event tap was disabled by macOS.
    public mutating func reset() {
        fnWasDown = false
        rightCommandWasDown = false
        rightOptionWasDown = false
    }

    /// Decodes a raw CGEvent into a transition, or `nil` when nothing relevant changed.
    public mutating func decode(
        type: CGEventType,
        flags: CGEventFlags,
        keyCode: Int64,
        isRepeat: Bool
    ) -> HotkeyInputEvent? {
        switch type {
        case .tapDisabledByTimeout:
            return .tapDisabledByTimeout
        case .tapDisabledByUserInput:
            return .tapDisabledByUserInput
        case .flagsChanged:
            let fnDown = flags.contains(.maskSecondaryFn)
            if fnDown != fnWasDown {
                fnWasDown = fnDown
                return fnDown ? .keyDown(.fn) : .keyUp(.fn)
            }
            if keyCode == 54 {
                let down = flags.contains(Self.rightCommandDeviceFlag)
                if down != rightCommandWasDown {
                    rightCommandWasDown = down
                    return down ? .keyDown(.rightCommand) : .keyUp(.rightCommand)
                }
            }
            if keyCode == 61 {
                let down = flags.contains(Self.rightOptionDeviceFlag)
                if down != rightOptionWasDown {
                    rightOptionWasDown = down
                    return down ? .keyDown(.rightOption) : .keyUp(.rightOption)
                }
            }
            return nil
        case .keyDown:
            if isRepeat { return nil }
            if keyCode == 8, flags.contains([.maskControl, .maskCommand]) {
                return .copyLastDictation
            }
            if let key = PTTKey.functionKey(forKeyCode: keyCode) {
                return .keyDown(key)
            }
            return nil
        case .keyUp:
            if let key = PTTKey.functionKey(forKeyCode: keyCode) {
                return .keyUp(key)
            }
            return nil
        default:
            return nil
        }
    }
}

public struct HotkeyDispatch: Equatable, Sendable {
    public let actions: [HotkeyAction]
    public let shouldReenableTap: Bool
    public let consumeEvent: Bool

    public init(actions: [HotkeyAction] = [], shouldReenableTap: Bool = false, consumeEvent: Bool = false) {
        self.actions = actions
        self.shouldReenableTap = shouldReenableTap
        self.consumeEvent = consumeEvent
    }
}

/// Pure event processor shared by the live `CGEventTapWatchdog` and unit tests.
public struct HotkeyEventProcessor: Sendable {
    public private(set) var stateMachine: HotkeyStateMachine
    private var tracker = HotkeyModifierTracker()

    public init(configuration: HotkeyConfiguration = HotkeyConfiguration()) {
        self.stateMachine = HotkeyStateMachine(configuration: configuration)
    }

    public var isCapturing: Bool { stateMachine.isCapturing }

    public mutating func updateConfiguration(_ configuration: HotkeyConfiguration) -> [HotkeyAction] {
        stateMachine.updateConfiguration(configuration)
    }

    /// Processes one tap event. `secureInputEnabled` cancels/ignores PTT input
    /// when macOS secure event input (password fields) is active.
    public mutating func process(
        type: CGEventType,
        flags: CGEventFlags,
        keyCode: Int64,
        isRepeat: Bool,
        atMs: Int64,
        secureInputEnabled: Bool = false
    ) -> HotkeyDispatch {
        guard let input = tracker.decode(type: type, flags: flags, keyCode: keyCode, isRepeat: isRepeat) else {
            let isHeldFunctionKey = isRepeat && PTTKey.functionKey(forKeyCode: keyCode) != nil
            if type == .keyDown, !isHeldFunctionKey { stateMachine.handleOtherKey(atMs: atMs) }
            return HotkeyDispatch()
        }

        switch input {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS may have swallowed the key-up while the tap was disabled; reset
            // modifier tracking so the next press is never left stuck.
            tracker.reset()
            let reason: HotkeyCancelReason = .tapDisabled
            let actions = stateMachine.cancel(reason: reason, atMs: atMs)
            return HotkeyDispatch(actions: actions, shouldReenableTap: true, consumeEvent: false)

        case .copyLastDictation:
            guard !secureInputEnabled else { return HotkeyDispatch() }
            let actions = stateMachine.handleCopyLastDictation(atMs: atMs)
            return HotkeyDispatch(actions: actions, shouldReenableTap: false, consumeEvent: !actions.isEmpty)

        case let .keyDown(key):
            guard stateMachine.configuration.configuredKeys.contains(key) else {
                if key.isFunctionKey { stateMachine.handleOtherKey(atMs: atMs) }
                return HotkeyDispatch()
            }
            if secureInputEnabled {
                let actions = stateMachine.cancel(reason: .secureInput, atMs: atMs) + [.blockedBySecureInput]
                return HotkeyDispatch(actions: actions, shouldReenableTap: false, consumeEvent: false)
            }
            let actions = stateMachine.handleKeyDown(key, atMs: atMs)
            return HotkeyDispatch(actions: actions, shouldReenableTap: false, consumeEvent: false)

        case let .keyUp(key):
            guard stateMachine.configuration.configuredKeys.contains(key) else { return HotkeyDispatch() }
            if secureInputEnabled, stateMachine.isCapturing {
                let actions = stateMachine.cancel(reason: .secureInput, atMs: atMs)
                return HotkeyDispatch(actions: actions, shouldReenableTap: false, consumeEvent: false)
            }
            let actions = stateMachine.handleKeyUp(key, atMs: atMs)
            return HotkeyDispatch(actions: actions, shouldReenableTap: false, consumeEvent: false)
        }
    }

    public mutating func stop(atMs: Int64) -> [HotkeyAction] { stateMachine.stop(atMs: atMs) }

    public mutating func handleScreenLock(atMs: Int64) -> [HotkeyAction] {
        stateMachine.cancel(reason: .screenLocked, atMs: atMs)
    }

    public mutating func handleSecureInput(atMs: Int64) -> [HotkeyAction] {
        stateMachine.cancel(reason: .secureInput, atMs: atMs)
    }

    public mutating func cancel(reason: HotkeyCancelReason, atMs: Int64) -> [HotkeyAction] {
        stateMachine.cancel(reason: reason, atMs: atMs)
    }
}

/// Recovery policy for macOS disabling the event tap (TEST-005).
public enum WatchdogRecoveryPolicy {
    public static func shouldReenable(for type: CGEventType) -> Bool {
        type == .tapDisabledByTimeout || type == .tapDisabledByUserInput
    }

    public static func cancelReason(for type: CGEventType) -> HotkeyCancelReason? {
        shouldReenable(for: type) ? .tapDisabled : nil
    }
}
