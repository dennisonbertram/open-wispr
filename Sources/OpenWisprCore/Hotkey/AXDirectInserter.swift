import AppKit
import ApplicationServices
import Foundation

@MainActor
public protocol AXInserting: AnyObject {
    /// Attempts a direct `kAXSelectedTextAttribute` write + value-length read-back.
    func tryDirectInsert(text: String) -> Bool
    /// Deletes `text` if it stands right before the cursor.
    func tryDelete(text: String) -> Bool
}

public extension AXInserting {
    func tryDelete(text: String) -> Bool { false }
}

@MainActor
public protocol FocusedFieldProbing: AnyObject {
    /// Returns `true` when the system-wide focused UI element looks editable.
    func hasEditableFocusedElement() -> Bool
}

/// Direct `AXUIElement` insertion for the native AppKit allowlist (REQ-005 step 1).
/// Never touches the clipboard. Verifies the write via `kAXValueAttribute` length delta.
@MainActor
public final class AXDirectInserter: AXInserting, FocusedFieldProbing {
    /// Allowlisted native AppKit apps where `kAXSelectedTextAttribute` is settable.
    public static let allowlist: Set<String> = [
        "com.apple.Notes",
        "com.apple.mail",
        "com.apple.TextEdit",
        "com.apple.MobileSMS",
        "com.apple.dt.Xcode"
    ]

    public static func isAllowlisted(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return allowlist.contains(bundleID)
    }

    public init() {}

    private func focusedElement() -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        if let element = focusedElement(in: AXUIElementCreateSystemWide()) { return element }
        // macOS sometimes answers "cannot complete" for the whole system while the app itself still answers.
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return focusedElement(in: AXUIElementCreateApplication(app.processIdentifier))
    }

    private func focusedElement(in parent: AXUIElement) -> AXUIElement? {
        var focused: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(parent, kAXFocusedUIElementAttribute as CFString, &focused)
        guard status == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            return nil
        }
        return (focused as! AXUIElement)
    }

    public func tryDirectInsert(text: String) -> Bool {
        guard let element = focusedElement() else { return false }

        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue else {
            return false
        }

        var valueBefore: CFTypeRef?
        let beforeStatus = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueBefore)
        // An empty field may answer "no value".
        let beforeString = beforeStatus == .noValue ? "" : beforeStatus == .success ? valueBefore as? String : nil

        // If a selection is being replaced, the value grows by inserted - selected.
        var selectedLength = 0
        var rangeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
           let rangeRef, CFGetTypeID(rangeRef) == AXValueGetTypeID() {
            var range = CFRange()
            if AXValueGetValue(rangeRef as! AXValue, .cfRange, &range) {
                selectedLength = max(0, range.length)
            }
        }

        let setStatus = AXUIElementSetAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            text as CFTypeRef
        )
        guard setStatus == .success else { return false }

        var valueAfter: CFTypeRef?
        let afterStatus = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueAfter)
        guard afterStatus == .success, let afterString = valueAfter as? String else {
            // The write itself succeeded; do not risk a duplicate paste fallback.
            return true
        }
        return Self.didInsert(before: beforeString, after: afterString, inserted: text, selectedLength: selectedLength)
    }

    /// False only when the write demonstrably did nothing, which some apps report as success.
    /// Anything else must not be pasted as well, or the text could appear twice.
    static func didInsert(before: String?, after: String, inserted: String, selectedLength: Int) -> Bool {
        guard let before else { return true }
        // Unchanged is right only when the selection was replaced by as much text.
        return after != before || inserted.utf16.count == selectedLength
    }

    public func tryDelete(text: String) -> Bool {
        var valueRef: CFTypeRef?, rangeRef: CFTypeRef?
        var cursor = CFRange()
        guard let element = focusedElement(),
              AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success,
              let value = valueRef as? NSString,
              AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeRef, CFGetTypeID(rangeRef) == AXValueGetTypeID(),
              AXValueGetValue(rangeRef as! AXValue, .cfRange, &cursor), cursor.length == 0 else { return false }
        let length = (text as NSString).length
        let start = cursor.location - length
        guard length > 0, start >= 0, cursor.location <= value.length,
              value.substring(with: NSRange(location: start, length: length)) == text else { return false }
        var range = CFRange(location: start, length: length)
        guard let selection = AXValueCreate(.cfRange, &range),
              AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, selection) == .success
        else { return false }
        if AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, "" as CFString) == .success { return true }
        // Put the cursor back, or the next key would replace the selection.
        if let old = AXValueCreate(.cfRange, &cursor) {
            AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, old)
        }
        return false
    }

    public func hasEditableFocusedElement() -> Bool {
        guard let element = focusedElement() else { return false }

        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String {
            let editableRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
            if editableRoles.contains(role) { return true }
        }

        var settable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
           settable.boolValue {
            return true
        }

        var editableRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, "AXEditable" as CFString, &editableRef) == .success,
           let editable = editableRef as? Bool, editable {
            return true
        }
        return false
    }
}
