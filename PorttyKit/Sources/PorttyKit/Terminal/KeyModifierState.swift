import Foundation

/// The keys on the terminal's key bar, in display order (UI-SPEC "Key bar").
public enum KeyBarKey: CaseIterable, Sendable {
    case escape, tab, ctrl, opt, shift, left, up, down, right, pipe

    /// The one-shot modifier this key arms, if it is one.
    public var modifier: Modifier? {
        switch self {
        case .ctrl: .ctrl
        case .opt: .opt
        case .shift: .shift
        default: nil
        }
    }
}

public enum Modifier: Sendable {
    case ctrl, opt, shift
}

/// One-shot Ctrl, Opt and Shift for the key bar (CONTEXT key bar decision). Any number can be armed; the next key
/// sends with all of them and disarms all. Each encode yields the bytes of exactly one key, so the view sends one
/// input frame per key (CONTEXT wire rule).
///
/// Encodings follow xterm: modified cursor keys are `CSI 1 ; m <letter>` with m = 1 + shift 1 + opt 2 + ctrl 4,
/// Shift-Tab is `CSI Z`, Opt is an ESC prefix (meta), Ctrl maps letters, space and `@ [ \ ] ^ _ ?` to C0 codes.
public struct KeyModifierState: Sendable, Equatable {
    public private(set) var armed: Set<Modifier> = []

    public init() {}

    public mutating func toggle(_ modifier: Modifier) {
        if armed.remove(modifier) == nil { armed.insert(modifier) }
    }

    /// Bytes for a key-bar key. A modifier key toggles itself and returns nil. A plain arrow returns nil because
    /// only SwiftTerm knows whether application cursor mode is on (`sendKeyUp` and friends honour it).
    public mutating func encode(_ key: KeyBarKey) -> [UInt8]? {
        if let modifier = key.modifier {
            toggle(modifier)
            return nil
        }
        let mods = armed
        armed = []
        let meta: [UInt8] = mods.contains(.opt) ? [0x1B] : []
        switch key {
        case .escape:
            return meta + [0x1B]
        case .tab:
            return meta + (mods.contains(.shift) ? [0x1B, 0x5B, 0x5A] : [0x09])
        case .pipe:
            return meta + [mods.contains(.ctrl) ? 0x1C : 0x7C]
        case .left, .up, .down, .right:
            guard !mods.isEmpty else { return nil }
            let letter: Character = switch key {
            case .up: "A"
            case .down: "B"
            case .right: "C"
            default: "D"
            }
            var param = 1
            if mods.contains(.shift) { param += 1 }
            if mods.contains(.opt) { param += 2 }
            if mods.contains(.ctrl) { param += 4 }
            return Array("\u{1B}[1;\(param)\(letter)".utf8)
        case .ctrl, .opt, .shift:
            return nil
        }
    }

    /// Bytes for text typed on the soft keyboard while a modifier is armed; nil means "send it as typed".
    /// Disarms all modifiers. Multi-character text (a paste, a dictation chunk) is never modified.
    public mutating func encode(text: String) -> [UInt8]? {
        guard !armed.isEmpty else { return nil }
        let mods = armed
        armed = []
        guard text.count == 1 else { return nil }
        // Return is CR, as SwiftTerm sends it, so Opt-Return is ESC CR.
        var typed = text == "\n" ? "\r" : text
        if mods.contains(.shift) { typed = typed.uppercased() }
        var bytes = Array(typed.utf8)
        if mods.contains(.ctrl), bytes.count == 1, let code = Self.control(bytes[0]) { bytes = [code] }
        return mods.contains(.opt) ? [0x1B] + bytes : bytes
    }

    private static func control(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x61...0x7A: byte - 0x60            // a-z
        case 0x40...0x5F: byte & 0x1F            // @ A-Z [ \ ] ^ _
        case 0x20: 0x00                          // space
        case 0x3F: 0x7F                          // ?
        default: nil
        }
    }
}
