import Foundation
import Testing
@testable import PorttyKit

/// HID usage to DOM code and key names (plan 04-11): the codes the Mac viewer's encoder sends (input-v1.jsonl).
@Suite("HIDKeyCodesTests")
struct HIDKeyCodesTests {
    @Test(arguments: [
        (0x04, "KeyA"), (0x1D, "KeyZ"), (0x1E, "Digit1"), (0x27, "Digit0"), (0x28, "Enter"), (0x29, "Escape"),
        (0x2A, "Backspace"), (0x2B, "Tab"), (0x2C, "Space"), (0x2F, "BracketLeft"), (0x38, "Slash"),
        (0x3A, "F1"), (0x45, "F12"), (0x68, "F13"), (0x73, "F24"), (0x4A, "Home"), (0x4C, "Delete"),
        (0x4F, "ArrowRight"), (0x50, "ArrowLeft"), (0x51, "ArrowDown"), (0x52, "ArrowUp"), (0x59, "Numpad1"),
        (0x62, "Numpad0"), (0x64, "IntlBackslash"), (0x65, "ContextMenu"),
        (0xE0, "ControlLeft"), (0xE1, "ShiftLeft"), (0xE2, "AltLeft"), (0xE3, "MetaLeft"), (0xE7, "MetaRight"),
    ])
    func usageMapsToTheDomCode(usage: Int, code: String) {
        #expect(HIDKeyCodes.domCode(usage: usage) == code)
    }

    @Test func anUnknownUsageIsNil() {
        #expect(HIDKeyCodes.domCode(usage: 0x00) == nil)
        #expect(HIDKeyCodes.domCode(usage: 0x32) == nil)
        #expect(HIDKeyCodes.domCode(usage: 0xFF) == nil)
    }

    @Test func everyCodeOfTheValidKeyVectorsIsProducedBySomeUsage() throws {
        let text = String(decoding: try Fixtures.data("mac-v2.0.1", "input-v1.jsonl"), as: UTF8.self)
        var codes: Set<String> = []
        for line in text.split(separator: "\n") {
            let entry = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            let wire = try #require(entry["wire"] as? [String: Any])
            if entry["valid"] as? Bool == true, wire["t"] as? String == "key", let code = wire["code"] as? String {
                codes.insert(code)
            }
        }
        #expect(codes == ["KeyA", "MetaLeft", "ArrowDown"])
        let produced = Set((0...0xFF).compactMap { HIDKeyCodes.domCode(usage: $0) })
        #expect(codes.isSubset(of: produced))
    }

    @Test func keysThatTypeNothingUseTheirDomName() {
        #expect(HIDKeyCodes.domKey(usage: 0x29, characters: "\u{1B}") == "Escape")
        #expect(HIDKeyCodes.domKey(usage: 0x2B, characters: "\t") == "Tab")
        #expect(HIDKeyCodes.domKey(usage: 0x28, characters: "\r") == "Enter")
        #expect(HIDKeyCodes.domKey(usage: 0x51, characters: "") == "ArrowDown")
        #expect(HIDKeyCodes.domKey(usage: 0xE3, characters: "") == "Meta")
        #expect(HIDKeyCodes.domKey(usage: 0xE4, characters: "") == "Control")
        #expect(HIDKeyCodes.domKey(usage: 0x3E, characters: "") == "F5")
    }

    @Test func printableKeysUseTheTypedCharacters() {
        #expect(HIDKeyCodes.domKey(usage: 0x04, characters: "a") == "a")
        #expect(HIDKeyCodes.domKey(usage: 0x04, characters: "A") == "A")
        #expect(HIDKeyCodes.domKey(usage: 0x2C, characters: " ") == " ")
        #expect(HIDKeyCodes.domKey(usage: 0x04, characters: "\u{01}") == "Unidentified")
        #expect(HIDKeyCodes.domKey(usage: 0x04, characters: "") == "Unidentified")
    }

    @Test func onlyTheEightModifiersAreModifiers() {
        #expect((0xE0...0xE7).allSatisfy(HIDKeyCodes.isModifier))
        #expect(!HIDKeyCodes.isModifier(usage: 0x39))
        #expect(!HIDKeyCodes.isModifier(usage: 0x04))
    }
}
