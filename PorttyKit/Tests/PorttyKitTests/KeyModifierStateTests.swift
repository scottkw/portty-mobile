import Foundation
import Testing
@testable import PorttyKit

// Key-bar encodings: xterm modifier parameter 1 + shift 1 + opt 2 + ctrl 4 (ctlseqs "PC-Style Function Keys"),
// Shift-Tab is CSI Z, Opt is ESC-prefix meta (the Mac web client's xterm.js altIsMeta behaviour).

@Suite("KeyModifierStateTests")
struct KeyModifierStateTests {
    private static let esc: UInt8 = 0x1B

    private func state(_ armed: Modifier...) -> KeyModifierState {
        var state = KeyModifierState()
        for modifier in armed { state.toggle(modifier) }
        return state
    }

    @Test func escape() {
        var plain = state()
        #expect(plain.encode(.escape) == [0x1B])
        var opt = state(.opt)
        #expect(opt.encode(.escape) == [0x1B, 0x1B])
    }

    @Test func tab() {
        var plain = state()
        #expect(plain.encode(.tab) == [0x09])
        var shift = state(.shift)
        #expect(shift.encode(.tab) == [0x1B, 0x5B, 0x5A])
    }

    @Test func pipe() {
        var plain = state()
        #expect(plain.encode(.pipe) == [0x7C])
        var ctrl = state(.ctrl)
        #expect(ctrl.encode(.pipe) == [0x1C])
        var opt = state(.opt)
        #expect(opt.encode(.pipe) == [0x1B, 0x7C])
    }

    @Test func plainArrowsAreLeftToSwiftTermForApplicationCursorMode() {
        for key in [KeyBarKey.left, .up, .down, .right] {
            var plain = state()
            #expect(plain.encode(key) == nil)
        }
    }

    private static let upCases: [([Modifier], String)] = [
        ([.shift], "\u{1B}[1;2A"),
        ([.opt], "\u{1B}[1;3A"),
        ([.ctrl], "\u{1B}[1;5A"),
        ([.ctrl, .shift], "\u{1B}[1;6A"),
    ]

    @Test(arguments: upCases)
    func modifiedUpArrow(armed: [Modifier], expected: String) {
        var s = KeyModifierState()
        for modifier in armed { s.toggle(modifier) }
        #expect(s.encode(.up) == Array(expected.utf8))
        #expect(s.armed.isEmpty)
    }

    @Test func modifiedArrowLetters() {
        var left = state(.ctrl)
        #expect(left.encode(.left) == Array("\u{1B}[1;5D".utf8))
        var down = state(.ctrl)
        #expect(down.encode(.down) == Array("\u{1B}[1;5B".utf8))
        var right = state(.ctrl)
        #expect(right.encode(.right) == Array("\u{1B}[1;5C".utf8))
    }

    private static let typedCases: [(String, [Modifier], [UInt8])] = [
        ("c", [.ctrl], [0x03]),
        ("C", [.ctrl], [0x03]),
        ("[", [.ctrl], [0x1B]),
        (" ", [.ctrl], [0x00]),
        ("@", [.ctrl], [0x00]),
        ("?", [.ctrl], [0x7F]),
        ("a", [.shift], [0x41]),
        ("a", [.opt], [0x1B, 0x61]),
        ("é", [.opt], [0x1B, 0xC3, 0xA9]),
        ("c", [.ctrl, .opt], [0x1B, 0x03]),
        ("\n", [.opt], [0x1B, 0x0D]),
    ]

    @Test(arguments: typedCases)
    func typedText(text: String, armed: [Modifier], expected: [UInt8]) {
        var s = KeyModifierState()
        for modifier in armed { s.toggle(modifier) }
        #expect(s.encode(text: text) == expected)
        #expect(s.armed.isEmpty)
    }

    @Test func typedTextWithNothingArmedIsLeftToSwiftTerm() {
        var plain = state()
        #expect(plain.encode(text: "c") == nil)
    }

    @Test func everyEncodeDisarmsAll() {
        for key in [KeyBarKey.escape, .tab, .left, .up, .down, .right, .pipe] {
            var s = state(.ctrl, .opt, .shift)
            _ = s.encode(key)
            #expect(s.armed.isEmpty)
        }
    }

    @Test func toggleArmsAndDisarms() {
        var s = KeyModifierState()
        s.toggle(.ctrl)
        #expect(s.armed == [.ctrl])
        s.toggle(.ctrl)
        #expect(s.armed.isEmpty)
    }

    @Test func ctrlAndOptArmTogether() {
        let s = state(.ctrl, .opt)
        #expect(s.armed == [.ctrl, .opt])
    }

    @Test func modifierKeysToggleAndSendNothing() {
        var s = KeyModifierState()
        #expect(s.encode(.ctrl) == nil)
        #expect(s.encode(.shift) == nil)
        #expect(s.armed == [.ctrl, .shift])
        #expect(s.encode(.ctrl) == nil)
        #expect(s.armed == [.shift])
    }

    @Test func multiCharacterTextIsSentAsTypedAndDisarms() {
        var s = state(.ctrl)
        #expect(s.encode(text: "hello") == nil)
        #expect(s.armed.isEmpty)
    }
}
