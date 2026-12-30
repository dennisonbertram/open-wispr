import CoreGraphics
import Foundation

/// Push-to-talk keys supported by `REQ-003`: `fn` (maskSecondaryFn) plus a second
/// external-keyboard key (Right ⌘, Right Option, F13–F19).
public enum PTTKey: String, Codable, CaseIterable, Identifiable, Sendable {
    case fn
    case rightCommand
    case rightOption
    case f13, f14, f15, f16, f17, f18, f19

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fn: return "fn (Globe)"
        case .rightCommand: return "Right ⌘"
        case .rightOption: return "Right ⌥"
        default: return rawValue.uppercased()
        }
    }

    /// ISO keyboards map Right Option to AltGr; Settings must show a warning.
    public var isISOAltGrRisk: Bool { self == .rightOption }

    /// Device keyCode for `flagsChanged` modifiers and `F13–F19`; `nil` for `fn`,
    /// which is detected via `CGEventFlags.maskSecondaryFn`.
    public var keyCode: Int64? {
        switch self {
        case .fn: return nil
        case .rightCommand: return 54
        case .rightOption: return 61
        case .f13: return 105
        case .f14: return 106
        case .f15: return 107
        case .f16: return 108
        case .f17: return 109
        case .f18: return 110
        case .f19: return 111
        }
    }

    public var flagMask: CGEventFlags? {
        switch self {
        case .fn: return .maskSecondaryFn
        case .rightCommand: return .maskCommand
        case .rightOption: return .maskAlternate
        default: return nil
        }
    }

    public var isModifierKey: Bool { flagMask != nil }

    public var isFunctionKey: Bool {
        guard let keyCode else { return false }
        return (105...111).contains(keyCode)
    }

    public static func functionKey(forKeyCode keyCode: Int64) -> PTTKey? {
        switch keyCode {
        case 105: return .f13
        case 106: return .f14
        case 107: return .f15
        case 108: return .f16
        case 109: return .f17
        case 110: return .f18
        case 111: return .f19
        default: return nil
        }
    }
}

/// Mutually exclusive activation modes (`A-04`).
public enum ActivationMode: String, Codable, CaseIterable, Sendable {
    case hold
    case toggle

    public var title: String {
        switch self {
        case .hold: return "Hold to Talk"
        case .toggle: return "Tap to Toggle"
        }
    }
}

public struct HotkeyConfiguration: Equatable, Sendable {
    public static let minRestoreDelayMs = 150
    public static let maxRestoreDelayMs = 800
    public static let defaultRestoreDelayMs = 400
    public static let defaultShortTapThresholdMs: Int64 = 400
    /// The longest pause between two taps that belong together.
    public static let tapGapMs: Int64 = 350

    public var activationMode: ActivationMode
    public var primaryKey: PTTKey
    public var secondaryKey: PTTKey?
    public var pasteRestoreDelayMs: Int
    public var shortTapThresholdMs: Int64
    public var copyLastShortcutEnabled: Bool

    public init(
        activationMode: ActivationMode = .hold,
        primaryKey: PTTKey = .fn,
        secondaryKey: PTTKey? = nil,
        pasteRestoreDelayMs: Int = HotkeyConfiguration.defaultRestoreDelayMs,
        shortTapThresholdMs: Int64 = HotkeyConfiguration.defaultShortTapThresholdMs,
        copyLastShortcutEnabled: Bool = true
    ) {
        self.activationMode = activationMode
        self.primaryKey = primaryKey
        self.secondaryKey = secondaryKey
        self.pasteRestoreDelayMs = Self.clampRestoreDelay(pasteRestoreDelayMs)
        self.shortTapThresholdMs = shortTapThresholdMs
        self.copyLastShortcutEnabled = copyLastShortcutEnabled
    }

    public static func clampRestoreDelay(_ milliseconds: Int) -> Int {
        min(max(milliseconds, minRestoreDelayMs), maxRestoreDelayMs)
    }

    public mutating func setRestoreDelay(_ milliseconds: Int) {
        pasteRestoreDelayMs = Self.clampRestoreDelay(milliseconds)
    }

    /// Up to two configured PTT keys (primary + optional secondary).
    public var configuredKeys: [PTTKey] {
        var keys = [primaryKey]
        if let secondaryKey, secondaryKey != primaryKey {
            keys.append(secondaryKey)
        }
        return keys
    }
}

public enum HotkeyCancelReason: String, Equatable, Sendable {
    case screenLocked
    case secureInput
    case tapDisabled
    case userCancel
}

public enum HotkeyAction: Equatable, Sendable {
    case startDictation(trigger: PTTKey)
    case stopDictation(heldMs: Int64)
    case cancelDictation(reason: HotkeyCancelReason)
    case shortTapIgnored(heldMs: Int64)
    case copyLastDictation
    /// The key was pressed while an app has a password field open, which hides the keyboard from other apps.
    case blockedBySecureInput
    /// Three quick taps.
    case deleteLastDictation
}

/// Decoded tap events (pure, testable).
public enum HotkeyInputEvent: Equatable, Sendable {
    case keyDown(PTTKey)
    case keyUp(PTTKey)
    case copyLastDictation
    case tapDisabledByTimeout
    case tapDisabledByUserInput
}
