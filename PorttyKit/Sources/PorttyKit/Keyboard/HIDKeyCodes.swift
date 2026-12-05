import Foundation

/// USB HID keyboard usages (UIKeyboardHIDUsage values) to the DOM `KeyboardEvent.code` and `key` names the Mac viewer's
/// encoder sends (desktopInput.ts, input-v1.jsonl). The codes name physical keys, so they do not depend on the layout.
public enum HIDKeyCodes {
    private static let named: [Int: String] = {
        var table: [Int: String] = [
            0x28: "Enter", 0x29: "Escape", 0x2A: "Backspace", 0x2B: "Tab", 0x2C: "Space", 0x2D: "Minus", 0x2E: "Equal",
            0x2F: "BracketLeft", 0x30: "BracketRight", 0x31: "Backslash", 0x32: "Backslash", 0x33: "Semicolon",
            0x34: "Quote", 0x35: "Backquote", 0x36: "Comma", 0x37: "Period", 0x38: "Slash", 0x39: "CapsLock",
            0x46: "PrintScreen", 0x47: "ScrollLock", 0x48: "Pause", 0x49: "Insert", 0x4A: "Home", 0x4B: "PageUp",
            0x4C: "Delete", 0x4D: "End", 0x4E: "PageDown", 0x4F: "ArrowRight", 0x50: "ArrowLeft", 0x51: "ArrowDown",
            0x52: "ArrowUp", 0x53: "NumLock", 0x54: "NumpadDivide", 0x55: "NumpadMultiply", 0x56: "NumpadSubtract",
            0x57: "NumpadAdd", 0x58: "NumpadEnter", 0x62: "Numpad0", 0x63: "NumpadDecimal", 0x64: "IntlBackslash",
            0x65: "ContextMenu", 0x67: "NumpadEqual", 0x85: "NumpadComma", 0x87: "IntlRo", 0x89: "IntlYen",
            0x90: "Lang1", 0x91: "Lang2",
            0xE0: "ControlLeft", 0xE1: "ShiftLeft", 0xE2: "AltLeft", 0xE3: "MetaLeft",
            0xE4: "ControlRight", 0xE5: "ShiftRight", 0xE6: "AltRight", 0xE7: "MetaRight",
        ]
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        for (i, letter) in letters.enumerated() { table[0x04 + i] = "Key\(letter)" }
        for i in 1...9 {
            table[0x1D + i] = "Digit\(i)"
            table[0x58 + i] = "Numpad\(i)"
        }
        table[0x27] = "Digit0"
        for i in 1...12 { table[0x39 + i] = "F\(i)" }
        for i in 13...24 { table[0x68 + i - 13] = "F\(i)" }
        return table
    }()

    /// DOM `key` names of the keys that type nothing (the UI Events key values).
    private static let keyNames: [String: String] = [
        "Enter": "Enter", "Escape": "Escape", "Backspace": "Backspace", "Tab": "Tab", "CapsLock": "CapsLock",
        "PrintScreen": "PrintScreen", "ScrollLock": "ScrollLock", "Pause": "Pause", "Insert": "Insert", "Home": "Home",
        "PageUp": "PageUp", "Delete": "Delete", "End": "End", "PageDown": "PageDown", "ArrowRight": "ArrowRight",
        "ArrowLeft": "ArrowLeft", "ArrowDown": "ArrowDown", "ArrowUp": "ArrowUp", "NumLock": "NumLock",
        "NumpadEnter": "Enter", "ContextMenu": "ContextMenu",
        "ControlLeft": "Control", "ControlRight": "Control", "ShiftLeft": "Shift", "ShiftRight": "Shift",
        "AltLeft": "Alt", "AltRight": "Alt", "MetaLeft": "Meta", "MetaRight": "Meta",
    ]

    /// The DOM code of a HID usage, or nil for a usage the table does not know (such a key is not sent).
    public static func domCode(usage: Int) -> String? { named[usage] }

    /// True for the eight modifier keys (usages 0xE0 to 0xE7).
    public static func isModifier(usage: Int) -> Bool { (0xE0...0xE7).contains(usage) }

    /// The DOM key: the name of a key that types nothing (Escape, Tab, Enter, ArrowLeft, Meta, F5...), otherwise the
    /// typed characters ("Unidentified" when there are none or they are control characters).
    public static func domKey(usage: Int, characters: String) -> String {
        if let code = named[usage] {
            if let name = keyNames[code] { return name }
            if code.hasPrefix("F"), Int(code.dropFirst()) != nil { return code }
        }
        let printable = !characters.isEmpty
            && characters.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
        return printable ? characters : "Unidentified"
    }
}
