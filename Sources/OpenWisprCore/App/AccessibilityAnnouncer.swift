import AppKit

/// Post-microphone VoiceOver announcements (`REQ-020`). Announcements are posted
/// only after audio capture and dictation processing have finished, never while
/// the microphone is open.
@MainActor
public enum AccessibilityAnnouncer {
    nonisolated public static func announcement(for outcome: InsertionOutcome) -> String {
        switch outcome {
        case .directAX, .transientPaste:
            return "Dictation inserted."
        case .unfocusedFallback:
            return "No text field focused. Press Control Command C to copy your dictation."
        case .largeClipboardFallback:
            return "Your clipboard is too large to restore. Press Control Command C to copy your dictation."
        }
    }

    public static func post(_ message: String) {
        guard !message.isEmpty else { return }
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue
            ]
        )
    }

    public static func announcePostMic(outcome: InsertionOutcome) {
        post(announcement(for: outcome))
    }
}
