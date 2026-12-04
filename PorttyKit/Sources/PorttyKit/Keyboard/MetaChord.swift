import Foundation

/// Option as Meta with Shift kept (SwiftTerm #591: it sends ESC + `charactersIgnoringModifiers`, which drops Shift,
/// so Option+Shift+; sent ESC ; and Option+Shift+[ a bare CSI introducer).
///
/// shortcut: the table is the US-ANSI layout only; other layouts return nil and keep SwiftTerm's behaviour. Add a
/// layout-aware table if a tester types on another layout.
public enum MetaChord {
    private static let shifted: [Character: Character] = [
        "`": "~", "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&", "8": "*", "9": "(", "0": ")",
        "-": "_", "=": "+", "[": "{", "]": "}", "\\": "|", ";": ":", "'": "\"", ",": "<", ".": ">", "/": "?",
    ]

    /// ESC plus the character `base` types under Shift or Caps Lock, or nil when they change nothing or `base` is not
    /// one character of the table (lower-case letters and the unshifted symbols).
    public static func encode(base: String, shift: Bool, capsLock: Bool) -> [UInt8]? {
        guard base.count == 1, let char = base.first, char.isASCII else { return nil }
        let out: Character
        if char.isLetter, char.isLowercase {
            out = shift != capsLock ? Character(char.uppercased()) : char
        } else if shift, let symbol = shifted[char] {
            out = symbol
        } else {
            return nil
        }
        guard out != char, let byte = out.asciiValue else { return nil }
        return [0x1B, byte]
    }
}
