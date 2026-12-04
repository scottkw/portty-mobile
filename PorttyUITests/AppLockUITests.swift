import XCTest

/// Plan 04-06: the app lock (QUICK-03). Face ID is the DEBUG scripted authenticator (`-uitest-biometrics match|fail`),
/// because the Simulator's Face ID cannot be scripted from XCUITest; real Face ID is an iPhone device row.
/// `UI_NO_MAC=1 scripts/ui-sim.sh iphone -only-testing:PorttyUITests/AppLockUITests`. No Mac is contacted.
final class AppLockUITests: PorttyUITestCase {
    private var cover: XCUIElement { element("lock.cover").firstMatch }

    private var lockCount: Int { Int(element("lock.count").firstMatch.value as? String ?? "") ?? -1 }

    /// A clean install with the lock turned on through Settings (the scripted match confirms it).
    private func turnLockOn() -> Bool {
        launch(reset: true, extra: ["-uitest-biometrics", "match"])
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
}
