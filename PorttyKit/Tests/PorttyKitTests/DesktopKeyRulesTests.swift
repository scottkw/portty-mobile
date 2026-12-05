import Foundation
import Testing
@testable import PorttyKit

/// HID usage to DOM code and key names (plan 04-11): the codes the Mac viewer's encoder sends (input-v1.jsonl).
@Suite("HIDKeyCodesTests")
struct HIDKeyCodesTests {
    @Test(arguments: [
        (0x04, "KeyA"), (0x1D, "KeyZ"), (0x1E, "Digit1"), (0x27, "Digit0"), (0x28, "Enter"), (0x29, "Escape"),
        (0x2A, "Backspace"), (0x2B, "Tab"), (0x2C, "Space"), (0x2F, "BracketLeft"), (0x38, "Slash"),
        // ISO "# ~" (0x32) is the same Mac key as 0x31 (kVK_ANSI_Backslash in the Mac keytable).
        (0x31, "Backslash"), (0x32, "Backslash"),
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
        #expect(HIDKeyCodes.domCode(usage: 0x66) == nil)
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

/// Key capture routing (plan 04-11, CONTEXT D-14, D-15, O-1): the release chord, forward or app shortcut, the Cmd hint.
@Suite("KeyCaptureRulesTests")
struct KeyCaptureRulesTests {
    private static let chord = KeyMods(ctrl: true, alt: true, meta: true)
    private static let cmd = KeyMods(meta: true)

    @Test func theReleaseChordIsControlOptionCommandReturn() {
        #expect(KeyCaptureRules.isReleaseChord(usage: 0x28, mods: Self.chord))
        // The Mac viewer does not check Shift either.
        #expect(KeyCaptureRules.isReleaseChord(usage: 0x28, mods: KeyMods(shift: true, ctrl: true, alt: true, meta: true)))
        #expect(!KeyCaptureRules.isReleaseChord(usage: 0x28, mods: KeyMods(ctrl: true, meta: true)))
        #expect(!KeyCaptureRules.isReleaseChord(usage: 0x28, mods: KeyMods(alt: true, meta: true)))
        #expect(!KeyCaptureRules.isReleaseChord(usage: 0x28, mods: KeyMods(ctrl: true, alt: true)))
        // The keypad's Enter has its own code (NumpadEnter), as in the Mac viewer.
        #expect(!KeyCaptureRules.isReleaseChord(usage: 0x58, mods: Self.chord))
        #expect(!KeyCaptureRules.isReleaseChord(usage: 0x29, mods: Self.chord))
    }

    @Test func withCaptureOffCmdChordsAreTheAppsAndOtherKeysForward() {
        #expect(KeyCaptureRules.route(usage: 0x06, mods: Self.cmd, captureOn: false, canControl: true) == .appShortcut)
        #expect(KeyCaptureRules.route(usage: 0xE3, mods: Self.cmd, captureOn: false, canControl: true) == .appShortcut)
        #expect(KeyCaptureRules.route(usage: 0x28, mods: Self.chord, captureOn: false, canControl: true) == .appShortcut)
        #expect(KeyCaptureRules.route(usage: 0x04, mods: KeyMods(), captureOn: false, canControl: true) == .forward)
        #expect(KeyCaptureRules.route(usage: 0x29, mods: KeyMods(), captureOn: false, canControl: true) == .forward)
        #expect(KeyCaptureRules.route(usage: 0x04, mods: KeyMods(ctrl: true, alt: true), captureOn: false, canControl: true) == .forward)
    }

    @Test func withCaptureOnEverythingForwardsExceptTheReleaseChord() {
        #expect(KeyCaptureRules.route(usage: 0x06, mods: Self.cmd, captureOn: true, canControl: true) == .forward)
        #expect(KeyCaptureRules.route(usage: 0xE3, mods: Self.cmd, captureOn: true, canControl: true) == .forward)
        #expect(KeyCaptureRules.route(usage: 0x04, mods: KeyMods(), captureOn: true, canControl: true) == .forward)
        #expect(KeyCaptureRules.route(usage: 0x28, mods: Self.chord, captureOn: true, canControl: true) == .releaseChord)
    }

    @Test func inViewOnlyOrWhileLockedNothingForwards() {
        #expect(KeyCaptureRules.route(usage: 0x04, mods: KeyMods(), captureOn: false, canControl: false) == .ignore)
        #expect(KeyCaptureRules.route(usage: 0x06, mods: Self.cmd, captureOn: true, canControl: false) == .ignore)
        // Cmd chords stay the app's, and the chord still gives the keyboard back.
        #expect(KeyCaptureRules.route(usage: 0x06, mods: Self.cmd, captureOn: false, canControl: false) == .appShortcut)
        #expect(KeyCaptureRules.route(usage: 0x28, mods: Self.chord, captureOn: true, canControl: false) == .releaseChord)
    }

    @Test func theCmdHintShowsForCmdChordsThatAreNotWindowOrGoShortcuts() {
        #expect(KeyCaptureRules.showsCmdHint(usage: 0x0E, mods: Self.cmd, captureOn: false)) // Cmd+K
        #expect(KeyCaptureRules.showsCmdHint(usage: 0x06, mods: Self.cmd, captureOn: false)) // Cmd+C
        #expect(KeyCaptureRules.showsCmdHint(usage: 0x27, mods: Self.cmd, captureOn: false)) // Cmd+0 (terminal only)
        #expect(KeyCaptureRules.showsCmdHint(usage: 0x2F, mods: Self.cmd, captureOn: false)) // Cmd+[ without Shift
        #expect(!KeyCaptureRules.showsCmdHint(usage: 0x11, mods: Self.cmd, captureOn: false)) // New Window
        #expect(!KeyCaptureRules.showsCmdHint(usage: 0x1A, mods: Self.cmd, captureOn: false)) // Close Window
        for usage in 0x1E...0x26 { #expect(!KeyCaptureRules.showsCmdHint(usage: usage, mods: Self.cmd, captureOn: false)) }
        let shiftCmd = KeyMods(shift: true, meta: true)
        #expect(!KeyCaptureRules.showsCmdHint(usage: 0x2F, mods: shiftCmd, captureOn: false)) // Previous Item
        #expect(!KeyCaptureRules.showsCmdHint(usage: 0x30, mods: shiftCmd, captureOn: false)) // Next Item
        #expect(!KeyCaptureRules.showsCmdHint(usage: 0x0E, mods: Self.cmd, captureOn: true))
        #expect(!KeyCaptureRules.showsCmdHint(usage: 0x0E, mods: KeyMods(), captureOn: false))
        #expect(!KeyCaptureRules.showsCmdHint(usage: 0xE3, mods: Self.cmd, captureOn: false)) // Cmd alone
    }
}
