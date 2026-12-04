import XCTest

/// Plan 04-04: hardware keyboard in the terminal (IPAD-02). Runs against the fake Mac `studio`, whose shell records
/// `cat > /tmp/pmkeys.bin` input for the `keys` Mac request, so no key reaches the real Mac:
/// `UI_NO_MAC=1 scripts/ui-sim.sh both -only-testing:PorttyUITests/HardwareKeyUITests`.
final class HardwareKeyUITests: PorttyUITestCase {
    private static let session = "shell"

    private func openSession() {
        launch(reset: true, extra: ["-uitest-scripted"])
        addTypedMac("studio.example")
        tapWhenReady(sessionRow(Self.session), timeout: 20)
        XCTAssertTrue(terminal(Self.session).waitForExistence(timeout: 20), "terminal missing")
        XCTAssertTrue(element(labelContains: "· Live").waitForExistence(timeout: 20), "never Live")
        sleep(1)  // past the replay grace
    }

    func testK1_TerminalKeyBytes() {
        openSession()
        typeInTerminal("cat > /tmp/pmkeys.bin\n")
        sleep(1)
        // XCUITest's hardware keyboard (Typist) generates no event for Escape, Home, End or Return on the iOS 27
        // Simulator ("Generating events -- []" in the log), so those keys are device row items; Return here is the
        // soft keyboard's. Cmd+Option+O must leave Option as Meta on (D-09).
        let keys: [(String, XCUIElement.KeyModifierFlags)] = [
            (XCUIKeyboardKey.tab.rawValue, []), (XCUIKeyboardKey.tab.rawValue, .shift),
            (XCUIKeyboardKey.upArrow.rawValue, []), (XCUIKeyboardKey.downArrow.rawValue, []),
            (XCUIKeyboardKey.rightArrow.rawValue, []), (XCUIKeyboardKey.leftArrow.rawValue, []),
            ("a", .control), ("[", .control), ("o", [.command, .option]), ("x", .option), (";", [.option, .shift]),
            ("a", [.option, .shift]),
        ]
        for (key, flags) in keys { app.typeKey(key, modifierFlags: flags) }
        typeInTerminal("\n")
        app.typeKey("d", modifierFlags: .control)
        sleep(1)
        let bytes = mac("keys")
        // Tab, Shift+Tab, arrows (normal cursor mode), Ctrl+a, Ctrl+[ = Esc, Option+x = ESC x (Cmd+Option+O sent
        // nothing), Option+Shift+; = ESC :, Option+Shift+a = ESC A, Return as LF through the tty.
        let expected = "091b5b5a1b5b411b5b421b5b431b5b44011b1b781b3a1b410a"
        let ok = bytes == expected
        let detail = "bytes at the Mac \(ok ? "match" : "differ: got \(bytes) want \(expected)")"
        report("K1", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }
}
