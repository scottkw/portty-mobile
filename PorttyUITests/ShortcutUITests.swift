import XCTest

/// Plan 04-05: the Cmd shortcuts as menu commands (IPAD-03). Runs against the fake Mac `studio`, so no key reaches
/// the real Mac: `UI_NO_MAC=1 scripts/ui-sim.sh both -only-testing:PorttyUITests/ShortcutUITests`.
final class ShortcutUITests: PorttyUITestCase {
    private static let session = "shell"

    private func openSession() {
        launch(reset: true, extra: ["-uitest-scripted"])
        addTypedMac("studio.example")
        tapWhenReady(sessionRow(Self.session), timeout: 20)
        XCTAssertTrue(terminal(Self.session).waitForExistence(timeout: 20), "terminal missing")
        XCTAssertTrue(element(labelContains: "· Live").waitForExistence(timeout: 20), "never Live")
        sleep(1)  // past the replay grace
    }

    private var findField: XCUIElement {
        app.textFields.matching(NSPredicate(format: "label == %@ OR placeholderValue == %@",
                                            "Find in scrollback", "Find in scrollback")).firstMatch
    }

    func testK2_CmdShortcuts() {
        openSession()
        var checks: [String] = []
        func check(_ name: String, _ ok: Bool) {
            checks.append("\(name) \(ok ? "ok" : "FAIL")")
        }

        // The Simulator drops the first hardware key while the soft keyboard is up (it switches to hardware-keyboard
        // mode); a device with a keyboard attached has no soft keyboard. An unbound chord takes that first event.
        app.typeKey("k", modifierFlags: [.command, .shift])
        sleep(1)
        app.typeKey("f", modifierFlags: .command)
        let find = findField.waitForExistence(timeout: 5)
        if !find {
            report("K2", "fail", "Simulator did not deliver Cmd chords (Cmd+F opened no find field)")
            XCTFail("Simulator did not deliver Cmd chords")
            return
        }
        check("Cmd+F", (findField.value(forKey: "hasKeyboardFocus") as? Bool) ?? false)

        let failed = checks.filter { $0.hasSuffix("FAIL") }
        let detail = checks.joined(separator: ", ")
        report("K2", failed.isEmpty ? "pass" : "fail", detail)
        XCTAssertTrue(failed.isEmpty, detail)
    }
}
