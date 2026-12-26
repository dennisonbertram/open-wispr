import CoreGraphics
import Foundation

/// Pure Hold/Toggle state machine for push-to-talk (REQ-003).
public struct HotkeyStateMachine: Sendable {
    public private(set) var configuration: HotkeyConfiguration
    public private(set) var isCapturing: Bool = false
    private var activeKey: PTTKey?
    private var startedAtMs: Int64 = 0

    public init(configuration: HotkeyConfiguration = HotkeyConfiguration()) {
        self.configuration = configuration
    }

    private func isConfigured(_ key: PTTKey) -> Bool {
        configuration.configuredKeys.contains(key)
    }

    public mutating func updateConfiguration(_ configuration: HotkeyConfiguration) {
        self.configuration = configuration
        if isCapturing, let activeKey, !configuration.configuredKeys.contains(activeKey) {
            isCapturing = false
            self.activeKey = nil
        }
    }

    public mutating func handleKeyDown(_ key: PTTKey, atMs: Int64) -> [HotkeyAction] {
        guard isConfigured(key) else { return [] }
        switch configuration.activationMode {
        case .hold:
            // Ignore key repeats and the secondary key while already capturing.
            guard !isCapturing else { return [] }
            isCapturing = true
            activeKey = key
            startedAtMs = atMs
            return [.startDictation(trigger: key)]
        case .toggle:
            if isCapturing {
                let held = max(0, atMs - startedAtMs)
                isCapturing = false
                activeKey = nil
                return [.stopDictation(heldMs: held)]
            }
            isCapturing = true
            activeKey = key
            startedAtMs = atMs
            return [.startDictation(trigger: key)]
        }
    }

    public mutating func handleKeyUp(_ key: PTTKey, atMs: Int64) -> [HotkeyAction] {
        guard isConfigured(key) else { return [] }
        guard configuration.activationMode == .hold else { return [] }
        guard isCapturing, activeKey == key else { return [] }
        let held = max(0, atMs - startedAtMs)
        isCapturing = false
        activeKey = nil
        if held < configuration.shortTapThresholdMs {
            return [.shortTapIgnored(heldMs: held)]
        }
        return [.stopDictation(heldMs: held)]
    }

    public mutating func handleCopyLastDictation(atMs: Int64) -> [HotkeyAction] {
        guard configuration.copyLastShortcutEnabled else { return [] }
        return [.copyLastDictation]
    }

    public mutating func cancel(reason: HotkeyCancelReason, atMs: Int64) -> [HotkeyAction] {
        guard isCapturing else { return [] }
        isCapturing = false
        activeKey = nil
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

    public mutating func updateConfiguration(_ configuration: HotkeyConfiguration) {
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
            guard stateMachine.configuration.configuredKeys.contains(key) else { return HotkeyDispatch() }
            if secureInputEnabled {
                let actions = stateMachine.cancel(reason: .secureInput, atMs: atMs)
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
