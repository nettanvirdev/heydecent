import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Types dictated text into whatever app has focus.
///
/// First tries Accessibility (replace the focused element's selection, then verify the value changed);
/// apps that don't expose an editable value through AX (Electron, web views, terminals…) get a
/// pasteboard + ⌘V fallback, after which the user's clipboard is restored.
enum TextInserter {
    /// Whether HeyDecent may insert text (Accessibility permission).
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Inserts `text` at the focused cursor. Returns false if it couldn't (e.g. no Accessibility access).
    @discardableResult
    static func insert(_ text: String) -> Bool {
        guard !text.isEmpty, AXIsProcessTrusted() else { return false }
        if insertViaAccessibility(text) { return true }
        return paste(text)
    }

    // MARK: Accessibility

    private static func insertViaAccessibility(_ text: String) -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else { return false }
        let element = focusedRef as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.25)

        // Only use AX when we can verify the result; otherwise paste (a "successful" AX write that
        // silently does nothing is common, and verifying avoids inserting twice).
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue,
              let before = stringValue(element) else { return false }

        guard AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success else { return false }
        guard let after = stringValue(element) else { return false }
        return after != before
    }

    private static func stringValue(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    // MARK: Pasteboard fallback

    private static func paste(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        let saved = snapshot(pasteboard)

        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else { return false }
        let ourChange = pasteboard.changeCount

        let source = CGEventSource(stateID: .combinedSessionState)
        let vKey = CGKeyCode(kVK_ANSI_V)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false) else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)

        // Give the target app time to read the pasteboard, then put the user's clipboard back
        // (unless something else has written to it meanwhile).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard pasteboard.changeCount == ourChange else { return }
            restore(saved, to: pasteboard)
        }
        return true
    }

    private static func snapshot(_ pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        (pasteboard.pasteboardItems ?? []).map { item in
            var entry: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { entry[type] = data }
            }
            return entry
        }
    }

    private static func restore(_ items: [[NSPasteboard.PasteboardType: Data]], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let restored = items.map { entry -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in entry { item.setData(data, forType: type) }
            return item
        }
        pasteboard.writeObjects(restored)
    }
}
