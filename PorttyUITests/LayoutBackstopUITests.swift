import XCTest

/// Plan 04-13 layout backstop (UI-SPEC UI Considerations): the activity banner, the lock cover and the Keyboard captured
/// pill at the largest accessibility text size, in iPhone landscape and on the iPad. Screenshots only (to PORTTY_UI_SHOTS,
/// under build/); Claude reviews them for clipped or truncated text. Fake Macs only, no Mac is contacted, no key is typed
/// on a desktop: `UI_NO_MAC=1 scripts/ui-sim.sh both -only-testing:PorttyUITests/LayoutBackstopUITests`.
final class LayoutBackstopUITests: PorttyUITestCase {
    private static let largest = "accessibility-extra-extra-extra-large"

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        mac("contentsize default")
        super.tearDown()
    }

    /// The largest text size, and iPhone landscape (the iPad stays as it is).
    private func largestText() {
        XCTAssertEqual(mac("contentsize \(Self.largest)"), "ok")
        if !isPad { XCUIDevice.shared.orientation = .landscapeLeft }
    }

    func testLB1_ActivityBanner() {
        // Set up at the default size: at the largest size "Type a Mac name" sits below the sheet's medium detent, off screen.
        launch(reset: true, extra: ["-uitest-scripted"])
        addTypedMac("studio.example")
        tapWhenReady(sessionRow("shell"), timeout: 20)
        XCTAssertTrue(element(labelContains: "· Live").waitForExistence(timeout: 20), "never Live")
        largestText()
        sleep(2)  // past the replay grace and the relayout
        typeInTerminal("printf '\\a'\n")
        let shown = element("banner.activity").waitForExistence(timeout: 3)
        shot("lb-banner")
        report("LB", shown ? "pass" : "fail", "activity banner at the largest size: shown \(shown); shot lb-banner-\(device)")
        XCTAssertTrue(shown)
    }

    func testLB2_LockCover() {
        // Turn the lock on at the default size (the Settings row is easy to reach there), then relaunch large and failing.
        launch(reset: true, extra: ["-uitest-biometrics", "match"])
        app.navigationBars["Macs"].buttons["Settings"].tap()
        let toggle = app.switches["settings.lock.toggle"].firstMatch
        for _ in 0..<2 where (toggle.value as? String) != "1" {  // a tap on the switch is sometimes dropped
            tapWhenReady(toggle.switches.firstMatch)  // the row's centre does not flip an iOS 26 Toggle
            let deadline = Date().addingTimeInterval(5)
            while (toggle.value as? String) != "1" && Date() < deadline { usleep(200_000) }
        }
        let on = (toggle.value as? String) == "1"
        app.buttons["Close Settings"].tap()
        sleep(1)  // let the setting reach cfprefsd before the kill
        app.terminate()

        largestText()
        app.launchArguments = ["-uitest-biometrics", "fail"]
        app.launch()
        let failed = element(labelContains: "Couldn't unlock Portty. Try again.").waitForExistence(timeout: 15)
        shot("lb-lock")
        app.terminate()
        launch(reset: true)  // clears the lock setting for the next suite and the hosted tests
        let ok = on && failed
        report("LB", ok ? "pass" : "fail", "lock cover after a failed unlock at the largest size: lock on \(on), failure line \(failed); shot lb-lock-\(device)")
        XCTAssertTrue(ok)
    }

    /// iPad only (capture is an iPad feature). Dry input is checked before Capture Keyboard is turned on; no key is typed.
    func testLB3_CapturePill() {
        guard isPad else {
            report("LB", "skip", "pill: iPad row")
            return
        }
        launch(reset: true, extra: ["-uitest-scripted", "-uitest-dry-input"])
        let mac = "imac-in-the-kitchen-with-a-long-name-for-text-checks"
        addTypedMac("\(mac).example")
        tapWhenReady(app.buttons["Desktop, \(mac)"].firstMatch, timeout: 20)
        XCTAssertTrue(element("desktop.inputProbe").waitForExistence(timeout: 10), "dry input is off")
        sleep(2)  // the fake Mac's hello grants Control a moment after the page loads
        let pill = element("capture.pill").firstMatch
        let capture = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Capture Keyboard")).firstMatch
        // The item shows only in Control, which the fake Mac's hello grants a moment after the page loads.
        for _ in 0..<6 where !pill.exists {
            tapWhenReady(app.buttons["desktop.options"].firstMatch)
            if capture.waitForExistence(timeout: 3) {
                capture.tap()
                _ = pill.waitForExistence(timeout: 5)
            } else {
                // Close the menu with a tap on the status title (a tap outside a menu only dismisses it; never the
                // stage, and never the options button, which the open menu may cover), then wait for Control.
                app.staticTexts["desktop.status"].firstMatch.tap()
                sleep(2)
            }
        }
        // Capture is turned on at the default size: at the largest size the item sits off screen in the long menu.
        if pill.exists {
            largestText()
            sleep(2)
        }
        let shown = pill.exists
        shot("lb-pill")
        report("LB", shown ? "pass" : "fail", "Keyboard captured pill at the largest size: shown \(shown); shot lb-pill-\(device)")
        XCTAssertTrue(shown)
    }
}
