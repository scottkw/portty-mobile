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
        // Esc, Return and Shift+Return in the field are device items: XCUITest's Typist generates no event for
        // Escape or Return on the iOS 27 Simulator (plan 04-04).
        tapWhenReady(app.buttons["Close Find"].firstMatch)
        check("Close Find", waitForNonExistence(findField, timeout: 5))

        // Font: Cmd+Plus on a US keyboard is Cmd+Shift+=. Sizes are read from a DEBUG element; the "{n} pt" HUD is
        // checked by WorkspaceCommandsTests (it lasts 1 s, often less than one XCUITest snapshot here).
        func fontSize() -> Int { Int(element("terminal.fontSize").firstMatch.value as? String ?? "") ?? -1 }
        func fontBecomes(_ size: Int) -> Bool {
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline, fontSize() != size { usleep(200_000) }
            return fontSize() == size
        }
        let start = fontSize()
        app.typeKey("=", modifierFlags: [.command, .shift])
        check("Cmd+Plus", start > 0 && fontBecomes(start + 1))
        app.typeKey("=", modifierFlags: .command)
        let plainEquals = fontBecomes(start + 2)  // reported, not asserted (UI-SPEC open row)
        app.typeKey("-", modifierFlags: .command)
        check("Cmd+Minus", fontBecomes((plainEquals ? start + 2 : start + 1) - 1))
        app.typeKey("0", modifierFlags: .command)
        check("Cmd+0", fontBecomes(start))

        // Go: studio's first row is its Desktop, then the long-named session, then shell.
        app.typeKey("1", modifierFlags: .command)
        check("Cmd+1", element("desktop.status").waitForExistence(timeout: 10))
        app.typeKey("]", modifierFlags: [.command, .shift])
        let long = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@ AND label ENDSWITH %@", "claude-code-", " terminal")).firstMatch
        check("Cmd+Shift+]", long.waitForExistence(timeout: 10))
        app.typeKey("[", modifierFlags: [.command, .shift])
        check("Cmd+Shift+[", element("desktop.status").waitForExistence(timeout: 10))

        // New Window: iPad only; on iPhone the item is absent, so the count stays.
        let windows = element("workspace.windowCount").firstMatch
        let before = Int(windows.value as? String ?? "") ?? -1
        app.typeKey("n", modifierFlags: .command)
        let expected = isPad ? before + 1 : before
        var after = before
        let deadline = Date().addingTimeInterval(isPad ? 10 : 3)
        repeat {
            usleep(300_000)
            after = Int(element("workspace.windowCount").firstMatch.value as? String ?? "") ?? -1
        } while Date() < deadline && after != expected
        if !isPad { sleep(2); after = Int(element("workspace.windowCount").firstMatch.value as? String ?? "") ?? -1 }
        check("Cmd+N \(before)->\(after)", before > 0 && after == expected)
        checks.append("Cmd+= alone \(plainEquals ? "works" : "does nothing")")

        let failed = checks.filter { $0.hasSuffix("FAIL") }
        let detail = checks.joined(separator: ", ")
        report("K2", failed.isEmpty ? "pass" : "fail", detail)
        XCTAssertTrue(failed.isEmpty, detail)
    }
}
