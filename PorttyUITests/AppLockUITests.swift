import XCTest

/// Plan 04-06: the app lock (QUICK-03). Face ID is the DEBUG scripted authenticator (`-uitest-biometrics match|fail`),
/// because the Simulator's Face ID cannot be scripted from XCUITest; real Face ID is an iPhone device row.
/// `UI_NO_MAC=1 scripts/ui-sim.sh iphone -only-testing:PorttyUITests/AppLockUITests`. No Mac is contacted.
final class AppLockUITests: PorttyUITestCase {
    private var cover: XCUIElement { element("lock.cover").firstMatch }

    private var lockCount: Int { Int(element("lock.count").firstMatch.value as? String ?? "") ?? -1 }

    /// A clean install with the lock turned on through Settings (the scripted match confirms it).
    private func turnLockOn(extra: [String] = []) -> Bool {
        launch(reset: true, extra: ["-uitest-biometrics", "match"] + extra)
        app.navigationBars["Macs"].buttons["Settings"].tap()
        let toggle = app.switches["settings.lock.toggle"].firstMatch
        // The row's centre does not flip a SwiftUI Toggle on iOS 26; the inner switch does.
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        tapWhenReady(toggle.switches.firstMatch)
        let on = waitFor { (toggle.value as? String) == "1" }
        if !on { print(app.debugDescription) }
        let label = toggle.label
        app.buttons["Close Settings"].tap()
        XCTAssertTrue(waitForNonExistence(toggle, timeout: 5))
        XCTAssertEqual(label, "Require Face ID")
        return on
    }

    private func waitFor(_ timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            usleep(200_000)
        }
        return condition()
    }

    /// A tap at the Settings button's place opens Settings only when nothing covers the list. A coordinate tap,
    /// because isHittable is false for the iOS 26 glass toolbar buttons even when they are uncovered.
    private func settingsOpens() -> Bool {
        let button = app.navigationBars["Macs"].buttons["Settings"]
        guard button.waitForExistence(timeout: 5) else { return false }
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        guard app.navigationBars["Settings"].waitForExistence(timeout: 3) else { return false }
        app.buttons["Close Settings"].tap()
        _ = waitForNonExistence(app.navigationBars["Settings"], timeout: 5)
        return true
    }

    func testL1_LockAtLaunch() {
        let on = turnLockOn()
        XCTAssertTrue(on, "the lock did not turn on")
        sleep(1)  // let the setting reach cfprefsd before the kill
        app.terminate()

        // A failed Face ID keeps the cover with the failure line and the button.
        app.launchArguments = ["-uitest-biometrics", "fail"]
        app.launch()
        let covered = cover.waitForExistence(timeout: 15)
        let failedLine = element(labelContains: "Couldn't unlock Portty. Try again.").waitForExistence(timeout: 5)
        let button = element("lock.unlock").firstMatch.exists
        let hidden = !settingsOpens()
        app.terminate()

        // A match: the app locked at launch, then the cover lifts and the list is reachable.
        app.launchArguments = ["-uitest-biometrics", "match"]
        app.launch()
        let lockedAtLaunch = waitFor(10) { lockCount == 1 }
        let lifted = waitForNonExistence(cover, timeout: 10)
        let reachable = settingsOpens()

        let ok = on && covered && failedLine && button && hidden && lockedAtLaunch && lifted && reachable
        report("L1", ok ? "pass" : "fail",
               "turned on \(on); fail: cover \(covered), failure line \(failedLine), Unlock Portty \(button), list hidden \(hidden); match: locked at launch \(lockedAtLaunch), cover lifted \(lifted), list reachable \(reachable)")
        XCTAssertTrue(ok)
    }

    func testL2_RelockAfterBackground() {
        let on = turnLockOn()
        XCTAssertTrue(on, "the lock did not turn on")
        let before = lockCount
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        let relocked = waitFor(10) { lockCount == before + 1 }
        let lifted = waitForNonExistence(cover, timeout: 10)
        let reachable = settingsOpens()

        let ok = on && before == 0 && relocked && lifted && reachable
        report("L2", ok ? "pass" : "fail",
               "turned on \(on) without locking \(before == 0); after Home and return: relocked \(relocked), cover lifted on a match \(lifted), list reachable \(reachable)")
        XCTAssertTrue(ok)
    }

    /// The terminal holds the soft keyboard exactly while Hide Keyboard is in its toolbar.
    private var keyboardUp: Bool { app.buttons["Hide Keyboard"].firstMatch.exists && !app.buttons["Show Keyboard"].exists }

    /// F1 (04-13 H2 on the iPhone): the soft keyboard sits in the system's own window, above the lock cover, so it
    /// showed over the app-switcher card. The cover now puts it away and gives it back after a match; a cover that
    /// stays (a failed Face ID at a cold launch that restores the session) shows no keyboard.
    func testL3_LockCoverPutsTheKeyboardAway() {
        let scripted = ["-uitest-scripted"]
        let on = turnLockOn(extra: scripted)
        XCTAssertTrue(on, "the lock did not turn on")
        addTypedMac("studio.example")
        tapWhenReady(sessionRow("shell"), timeout: 20)
        let live = element(labelContains: "· Live").waitForExistence(timeout: 20)
        let upBefore = waitFor(5) { keyboardUp }
        let softBefore = app.keyboards.count > 0
        // Control Center makes the scene inactive without leaving the foreground: the privacy cover goes up and the
        // keyboard must go down while it shows (what the app-switcher snapshot captures), then come back.
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.005))
            .press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.7)))
        let privacy = element("privacy.cover").firstMatch.waitForExistence(timeout: 5)
        let softUnderCover = app.keyboards.count > 0
        let upUnderCover = keyboardUp
        shot("l3-control-center")
        if privacy {
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
                .press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
        }
        let privacyLifted = waitForNonExistence(element("privacy.cover").firstMatch, timeout: 5)
        let upAfterPrivacy = waitFor(5) { keyboardUp }
        let privacyOK = !privacy || (!softUnderCover && !upUnderCover && privacyLifted && upAfterPrivacy)
        let privacyDetail = privacy
            ? "Control Center: privacy cover, soft keyboard drawn \(softUnderCover), terminal focused \(upUnderCover); closed: cover lifted \(privacyLifted), keyboard back \(upAfterPrivacy)"
            : "Control Center not drivable here (no privacy cover): device"

        let before = lockCount
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        let relocked = waitFor(10) { lockCount == before + 1 }
        let lifted = waitForNonExistence(cover, timeout: 10)
        let upAgain = waitFor(5) { keyboardUp }
        sleep(1)  // let the setting and the restored surface reach disk before the kill
        app.terminate()

        app.launchArguments = ["-uitest-biometrics", "fail"] + scripted
        app.launch()
        let covered = cover.waitForExistence(timeout: 15) && element(labelContains: "Couldn't unlock Portty").waitForExistence(timeout: 10)
        sleep(3)  // the restored terminal asks for the keyboard shortly after launch
        let softWhileCovered = app.keyboards.count > 0
        shot("l3-cover-cold-fail")
        app.terminate()

        let ok = on && live && upBefore && privacyOK && relocked && lifted && upAgain && covered && !softWhileCovered
        let detail = "turned on \(on); session Live \(live), keyboard up \(upBefore) (soft keyboard drawn \(softBefore)); \(privacyDetail); Home and return: relocked \(relocked), cover lifted \(lifted), keyboard back \(upAgain); cold launch with a failed match: cover \(covered), soft keyboard over it \(softWhileCovered)"
        report("L3", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }
}
