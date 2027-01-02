import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation

/// Outcome of a single cursor insertion attempt (`architecture.md` §4).
public enum InsertionOutcome: Equatable, Sendable {
    case directAX
    case transientPaste
    case unfocusedFallback
    case largeClipboardFallback
}

/// Why insertion took the unfocused fallback path (REQ-006).
public enum InsertionFallbackReason: String, Equatable, Sendable {
    case noFocusedField
    case secureInput
    case permissionBlocked
}

/// Default real-world helpers for modifier-release waiting, Cmd+V posting, and delay.
public enum CursorInsertionDefaults {
    /// Waits until the PTT modifier keys (fn, Right ⌘, Right ⌥) are physically released.
    public static func waitForModifierRelease(maxWaitMs: Int = 600) async {
        let trackedKeys: [CGKeyCode] = [63, 54, 61]
        let deadline = Date().addingTimeInterval(Double(maxWaitMs) / 1000.0)
        while Date() < deadline, !Task.isCancelled {
            let anyDown = trackedKeys.contains { key in
                CGEventSource.keyState(.combinedSessionState, key: key)
            }
            if !anyDown { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    /// Set on every key press the app sends, so its own event tap can tell them from typing.
    public static let eventMark: Int64 = 0x4F57_5350

    /// Posts a clean `Cmd+V` via `CGEvent`. Returns false if it could not be sent.
    @MainActor
    public static func postCommandV() -> Bool { post(key: 9, flags: .maskCommand, ownAction: "paste:") }

    /// Takes back what the app in front did last.
    @MainActor
    public static func postCommandZ() -> Bool { post(key: 6, flags: .maskCommand, ownAction: "undo:") }

    @MainActor
    public static func postBackspace() -> Bool { post(key: 51, flags: [], ownAction: "deleteBackward:") }

    /// Returns `false` when macOS will silently drop synthetic key events for the
    /// frontmost app (Accessibility / System & App Protection Override not granted,
    /// or macOS 27.3+ Choose Apps excluding this target bundle).
    @MainActor
    public static func canPostEvents(to bundleID: String?) -> Bool {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return true
        }
        switch ControlPermission.status {
        case .granted:
            return true
        case .notGranted:
            return CGPreflightPostEventAccess()
        case .chosenAppsOnly:
            guard let bundleID else { return true }
            return AXIsProcessTrustedWithOptions(
                ["AXTrustedCheckOptionTargetBundleIdentifier": bundleID] as CFDictionary
            )
        }
    }

    @MainActor
    private static func post(key: CGKeyCode, flags: CGEventFlags, ownAction: String) -> Bool {
        // Dictating into OpenWispr itself (e.g. onboarding practice field or
        // Settings): act in-process so we never depend on synthetic event
        // posting and never steal focus.
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return NSApp.sendAction(Selector((ownAction)), to: nil, from: nil)
        }
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else {
            return false
        }
        for event in [down, up] {
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: eventMark)
        }
        // On macOS 27.3+ an app granted only "Choose Apps" cannot post global
        // events, but it may post directly to an allowed target process.
        if ControlPermission.requiresScopedPosting,
           let targetPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           targetPID != ProcessInfo.processInfo.processIdentifier {
            down.postToPid(targetPID)
            usleep(8_000)
            up.postToPid(targetPID)
            return true
        }
        down.post(tap: .cghidEventTap)
        usleep(8_000)
        up.post(tap: .cghidEventTap)
        return true
    }

    public static func sleep(milliseconds ms: Int) async {
        // Detached so cancelling a new dictation task never skips the clipboard restore
        // of the previous insertion (which would leave transient dictation text behind).
        await Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: UInt64(max(0, ms)) * 1_000_000)
        }.value
    }
}

/// Clipboard-safe cursor insertion (`REQ-005`, `REQ-006`, `TEST-003`, `TEST-004`).
///
/// 1. `AXUIElement` direct insert on the native AppKit allowlist (zero clipboard touch).
/// 2. Unfocused / secure-input / large-clipboard guards never clobber the user's clipboard.
/// 3. Otherwise snapshots every UTI, waits for PTT key-up, writes with
///    `TransientType` + `AutoGeneratedType`, posts `Cmd+V`, and restores only if
///    `NSPasteboard.general.changeCount` still matches our write.
@MainActor
public final class CursorInsertionService {
    public let pasteboard: any PasteboardClient
    public let axInserter: any AXInserting
    public let focusedFieldProbe: any FocusedFieldProbing

    private let bundleIDProvider: @MainActor @Sendable () -> String?
    private let isSecureInputEnabled: @MainActor @Sendable () -> Bool
    private let canPostEvents: @MainActor @Sendable (String?) -> Bool
    private let waitForModifierRelease: @MainActor @Sendable () async -> Void
    private let postPasteKeystroke: @MainActor @Sendable () -> Bool
    private let postUndoKeystroke: @MainActor @Sendable () -> Bool
    private let postBackspace: @MainActor @Sendable () -> Bool
    private let sleep: @MainActor @Sendable (Int) async -> Void

    /// Their programs have no undo, so text is deleted letter by letter.
    static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "com.github.wez.wezterm", "org.alacritty", "dev.warp.Warp-Stable"
    ]
    /// Longer pastes may be shown in a terminal as one placeholder instead of the text.
    static let terminalDeleteLimit = 500

    /// Last completed dictation text kept in memory for `⌃⌘C` / Menu Bar Copy Last Dictation.
    public private(set) var lastDictationText: String?
    /// Reason for the most recent unfocused fallback (for Flow Bar copy).
    public private(set) var lastFallbackReason: InsertionFallbackReason?
    /// Whether the most recent insertion skipped the clipboard restore due to a race.
    public private(set) var lastRestoreSkippedForChangeCountRace = false

    public init(
        pasteboard: (any PasteboardClient)? = nil,
        axInserter: (any AXInserting)? = nil,
        focusedFieldProbe: (any FocusedFieldProbing)? = nil,
        bundleIDProvider: @escaping @MainActor @Sendable () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
        isSecureInputEnabled: @escaping @MainActor @Sendable () -> Bool = { IsSecureEventInputEnabled() },
        canPostEvents: @escaping @MainActor @Sendable (String?) -> Bool = { CursorInsertionDefaults.canPostEvents(to: $0) },
        waitForModifierRelease: @escaping @MainActor @Sendable () async -> Void = {
            await CursorInsertionDefaults.waitForModifierRelease()
        },
        postPasteKeystroke: @escaping @MainActor @Sendable () -> Bool = {
            CursorInsertionDefaults.postCommandV()
        },
        postUndoKeystroke: @escaping @MainActor @Sendable () -> Bool = { CursorInsertionDefaults.postCommandZ() },
        postBackspace: @escaping @MainActor @Sendable () -> Bool = { CursorInsertionDefaults.postBackspace() },
        sleep: @escaping @MainActor @Sendable (Int) async -> Void = { ms in
            await CursorInsertionDefaults.sleep(milliseconds: ms)
        }
    ) {
        self.pasteboard = pasteboard ?? SystemPasteboardClient()
        let defaultAX = AXDirectInserter()
        self.axInserter = axInserter ?? defaultAX
        self.focusedFieldProbe = focusedFieldProbe ?? defaultAX
        self.bundleIDProvider = bundleIDProvider
        self.isSecureInputEnabled = isSecureInputEnabled
        self.canPostEvents = canPostEvents
        self.waitForModifierRelease = waitForModifierRelease
        self.postPasteKeystroke = postPasteKeystroke
        self.postUndoKeystroke = postUndoKeystroke
        self.postBackspace = postBackspace
        self.sleep = sleep
    }

    /// Inserts `text` at the active cursor without polluting clipboard history.
    /// `onInserted` runs as soon as the text is sent, before the wait to restore the clipboard.
    public func insertAtCursor(
        text: String,
        restoreDelayMs: Int,
        onInserted: @MainActor () -> Void = {}
    ) async -> InsertionOutcome {
        lastFallbackReason = nil
        lastRestoreSkippedForChangeCountRace = false
        lastDictationText = text

        // 1. Secure input (password fields): never paste, never touch clipboard.
        if isSecureInputEnabled() {
            lastFallbackReason = .secureInput
            return .unfocusedFallback
        }

        // 2. Native AppKit allowlist: direct AX write, zero clipboard touch.
        let frontmostBundle = bundleIDProvider()
        if AXDirectInserter.isAllowlisted(bundleID: frontmostBundle),
           axInserter.tryDirectInsert(text: text) {
            onInserted()
            return .directAX
        }

        // 2b. Verify macOS allows posting synthetic Cmd+V to the frontmost app.
        guard canPostEvents(frontmostBundle) else {
            lastFallbackReason = .permissionBlocked
            return .unfocusedFallback
        }

        // 3. No editable focused field: keep text in memory for ⌃⌘C.
        guard focusedFieldProbe.hasEditableFocusedElement() else {
            lastFallbackReason = .noFocusedField
            return .unfocusedFallback
        }

        // 4. Snapshot clipboard unless > 25 MB or a promised file.
        let snapshot: PasteboardSnapshot
        switch pasteboard.snapshot() {
        case let .ok(saved):
            snapshot = saved
        case .tooLarge, .promisedFile:
            return .largeClipboardFallback
        }

        // 5. Wait for PTT modifiers, write transient text, paste, restore if untouched.
        await waitForModifierRelease()
        // A newer dictation has taken over. Its recording must not get this text.
        guard !Task.isCancelled else { return .unfocusedFallback }
        // The cursor may have moved to another app or a password field meanwhile.
        if isSecureInputEnabled() {
            lastFallbackReason = .secureInput
            return .unfocusedFallback
        }
        guard canPostEvents(bundleIDProvider()) else {
            lastFallbackReason = .permissionBlocked
            return .unfocusedFallback
        }
        guard focusedFieldProbe.hasEditableFocusedElement() else {
            lastFallbackReason = .noFocusedField
            return .unfocusedFallback
        }
        // If the user (or a password manager) copied something while we waited for
        // key-up, refresh the snapshot so we never restore stale clipboard content.
        var safeSnapshot = snapshot
        if pasteboard.changeCount != snapshot.changeCount {
            switch pasteboard.snapshot() {
            case let .ok(fresh):
                safeSnapshot = fresh
            case .tooLarge, .promisedFile:
                return .largeClipboardFallback
            }
        }
        pasteboard.clearContents()
        pasteboard.writeTransientString(text)
        let ourWriteChangeCount = pasteboard.changeCount
        guard postPasteKeystroke() else {
            if pasteboard.changeCount == ourWriteChangeCount { pasteboard.restore(safeSnapshot) }
            lastFallbackReason = .noFocusedField
            return .unfocusedFallback
        }
        onInserted()
        await sleep(restoreDelayMs)
        if pasteboard.changeCount == ourWriteChangeCount {
            pasteboard.restore(safeSnapshot)
        } else {
            lastRestoreSkippedForChangeCountRace = true
        }
        return .transientPaste
    }

    public var frontmostBundleID: String? { bundleIDProvider() }

    /// Removes text that was just inserted into the app in front. `isUntouched` says whether the user
    /// did anything since; it is asked again before each change. Returns false if the text is still there.
    public func deleteInserted(_ text: String, isUntouched: @MainActor () -> Bool) async -> Bool {
        await waitForModifierRelease()
        let app = bundleIDProvider()
        guard !Task.isCancelled, !isSecureInputEnabled(), isUntouched() else { return false }
        // Here the text before the cursor can be compared, so nothing is undone blindly.
        if AXDirectInserter.isAllowlisted(bundleID: app) { return axInserter.tryDelete(text: text) }
        guard canPostEvents(app), focusedFieldProbe.hasEditableFocusedElement() else { return false }
        guard let app, Self.terminals.contains(app) else { return postUndoKeystroke() }
        guard text.count <= Self.terminalDeleteLimit, !text.contains(where: \.isNewline) else { return false }
        for _ in text { guard isUntouched(), postBackspace() else { return false } }
        return true
    }

    /// Explicit user-facing Copy Last Dictation (Menu Bar / `⌃⌘C`). Returns `false`
    /// when there is no last dictation yet.
    @discardableResult
    public func copyLastDictationToPasteboard() -> Bool {
        guard let text = lastDictationText else { return false }
        pasteboard.clearContents()
        pasteboard.writePlainString(text)
        return true
    }

    public func storeLastDictation(_ text: String) {
        lastDictationText = text
    }
}
