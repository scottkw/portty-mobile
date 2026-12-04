import Testing
@testable import PorttyKit

// Option as Meta with Shift kept (SwiftTerm #591): ESC plus the US-ANSI shifted character.

@Suite("MetaChordTests")
struct MetaChordTests {
    private static let pairs: [(String, String)] = [
        ("`", "~"), ("1", "!"), ("2", "@"), ("3", "#"), ("4", "$"), ("5", "%"), ("6", "^"), ("7", "&"), ("8", "*"),
        ("9", "("), ("0", ")"), ("-", "_"), ("=", "+"), ("[", "{"), ("]", "}"), ("\\", "|"), (";", ":"), ("'", "\""),
        (",", "<"), (".", ">"), ("/", "?"),
    ]

    @Test func shiftedSymbol() {
        #expect(MetaChord.encode(base: ";", shift: true, capsLock: false) == [0x1B, 0x3A])
    }

    @Test func shiftedLetter() {
        #expect(MetaChord.encode(base: "a", shift: true, capsLock: false) == [0x1B, 0x41])
    }

    @Test func capsLockLetter() {
        #expect(MetaChord.encode(base: "a", shift: false, capsLock: true) == [0x1B, 0x41])
    }

    @Test func unchangedIsNil() {
        #expect(MetaChord.encode(base: "a", shift: false, capsLock: false) == nil)
        #expect(MetaChord.encode(base: "a", shift: true, capsLock: true) == nil)
        #expect(MetaChord.encode(base: ";", shift: false, capsLock: true) == nil)
    }

    @Test(arguments: pairs) func everyUSPair(base: String, shifted: String) {
        #expect(MetaChord.encode(base: base, shift: true, capsLock: false) == [0x1B] + Array(shifted.utf8))
    }

    @Test func everyLetter() {
        for scalar in UInt8(ascii: "a")...UInt8(ascii: "z") {
            let base = String(UnicodeScalar(scalar))
            #expect(MetaChord.encode(base: base, shift: true, capsLock: false) == [0x1B, scalar - 0x20])
        }
    }

    @Test func outsideTableIsNil() {
        #expect(Self.pairs.count == 21)
        #expect(MetaChord.encode(base: "é", shift: true, capsLock: false) == nil)
        #expect(MetaChord.encode(base: "ab", shift: true, capsLock: false) == nil)
        #expect(MetaChord.encode(base: "", shift: true, capsLock: false) == nil)
        #expect(MetaChord.encode(base: "A", shift: true, capsLock: false) == nil)
        #expect(MetaChord.encode(base: ":", shift: true, capsLock: false) == nil)
    }

    @Test func neverABareCSIIntroducer() {
        #expect(MetaChord.encode(base: "[", shift: true, capsLock: false) == [0x1B, UInt8(ascii: "{")])
    }
}
