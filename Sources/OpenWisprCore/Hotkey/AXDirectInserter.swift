import AppKit
import ApplicationServices
import Foundation

@MainActor
public protocol AXInserting: AnyObject {
    /// Attempts a direct `kAXSelectedTextAttribute` write + value-length read-back.
    func tryDirectInsert(text: String) -> Bool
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
        let beforeString = (beforeStatus == .success ? valueBefore as? String : nil) ?? ""
        let beforeLength = beforeString.utf16.count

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
        let delta = afterString.utf16.count - beforeLength
        let expectedDelta = text.utf16.count - selectedLength
        return delta == expectedDelta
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
