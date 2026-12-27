import AppKit

/// Types a growing transcript at the cursor as keyboard input. The clipboard is not touched.
///
/// This also works while the shortcut is held down: every event says explicitly that
/// no modifier is pressed, so apps see plain letters and not ⌘ shortcuts.
final class Typer {
    private var typed = 0 // characters of the transcript already typed

    static var allowed: Bool { AXIsProcessTrusted() }

    func begin() { typed = 0 }

    /// Whether dictated text needs a space first, given the character before the cursor.
    static func needsSpace(after previous: Character?) -> Bool {
        guard let previous else { return false }
        return previous.isLetter || previous.isNumber || ".,;:!?…)]}\"'”’%".contains(previous)
    }

    /// Nil when there is none, or when the app does not tell.
    private static func characterBeforeCursor() -> Character? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3) // a busy app must not hold up the typing
        func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var result: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
        }
        guard let focused = value(system, kAXFocusedUIElementAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.3)
        guard let selection = value(element, kAXSelectedTextRangeAttribute), CFGetTypeID(selection) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(selection as! AXValue, .cfRange, &range), range.location > 0 else { return nil }
        var before = CFRange(location: range.location - 1, length: 1)
        var text: CFTypeRef?
        if let parameter = AXValueCreate(.cfRange, &before),
           AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &text) == .success {
            return (text as? String)?.last
        }
        guard let all = value(element, kAXValueAttribute) as? NSString, range.location <= all.length else { return nil }
        return all.substring(with: NSRange(location: range.location - 1, length: 1)).last
    }

    func show(_ transcript: String) {
        let text = transcript.dropFirst(typed)
        guard !text.isEmpty else { return }
        if typed == 0, Self.needsSpace(after: Self.characterBeforeCursor()) { press(Array(" ".utf16)) }
        typed = transcript.count
        var piece: [UniChar] = []
        for character in text { // one event carries at most 20 UTF-16 units
            let units = Array(String(character).utf16)
            if piece.count + units.count > 20 { press(piece); piece = [] }
            piece += units
        }
        press(piece)
    }

    private func press(_ units: [UniChar]) {
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
            event?.flags = []
            event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event?.post(tap: .cgSessionEventTap)
        }
    }
}
