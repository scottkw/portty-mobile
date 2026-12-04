import XCTest

/// Plan 04-07: the iPhone quick check (QUICK-01, QUICK-02). Runs against the fake Mac `studio` (`-uitest-scripted`),
/// so no key reaches the real Mac: `UI_NO_MAC=1 scripts/ui-sim.sh iphone -only-testing:PorttyUITests/QuickCheckUITests`.
/// The timings are a Simulator early signal; the 10 s gate is the physical iPhone in plan 04-13. A quick action
/// launches the app with no arguments, so launches marked `-uitest-sticky` keep theirs for it (DEBUG only).
final class QuickCheckUITests: PorttyUITestCase {
    private static let session = "shell"
    private static let scripted = ["-uitest-scripted"]

    private var live: XCUIElement { element(labelContains: "· Live") }
    private var cover: XCUIElement { element("lock.cover").firstMatch }
    private var lockCount: Int { Int(element("lock.count").firstMatch.value as? String ?? "") ?? -1 }

    override func setUpWithError() throws {
        try super.setUpWithError()
        if isPad { throw XCTSkip("iPhone rows") }
    }

    /// Leaves no kept arguments, lock setting, history or Home Screen items behind for the next suite or the hosted
    /// unit tests (which run in this app).
    override func tearDown() {
        if !isPad {
            app.launchArguments = ["-uitest-reset"]
            app.launch()
            app.terminate()
        }
        super.tearDown()
    }

    private func waitFor(_ timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            usleep(200_000)
        }
        return condition()
    }

    private func openSession(_ extra: [String] = scripted, reset: Bool = true) {
        if reset { launch(reset: true, extra: extra) }
        addTypedMac("studio.example")
        tapWhenReady(sessionRow(Self.session), timeout: 20)
        XCTAssertTrue(terminal(Self.session).waitForExistence(timeout: 20), "terminal missing")
        XCTAssertTrue(live.waitForExistence(timeout: 20), "never Live")
    }

    /// The system back button of the compact stack.
    private func backToList() -> Bool {
        tapWhenReady(app.navigationBars.buttons.element(boundBy: 0))
        return app.navigationBars["Macs"].waitForExistence(timeout: 5)
    }

    /// Inside the screen: icons on other Home Screen pages report frames off to the side or zero.
    private func onScreen(_ element: XCUIElement) -> Bool {
        let frame = element.frame
        return !frame.isEmpty && springboard.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// Long-presses the Portty icon on the Home Screen and chooses the quick action titled `title`.
    private func chooseQuickAction(_ title: String) -> Bool {
        XCUIDevice.shared.press(.home)
        sleep(2)  // a press during the Home animation opens no menu
        // Springboard also lists a zero-size "Portty" icon (suggestions); take the one on the visible page, paging
        // right if a fresh install put it on a later page.
        let icons = springboard.icons.matching(identifier: "Portty")
        var icon: XCUIElement?
        for _ in 0..<4 {
            // A frame check: isHittable fails the test outright on a zero-size element.
            if waitFor(3, { icons.allElementsBoundByIndex.contains { onScreen($0) } }) {
                icon = icons.allElementsBoundByIndex.first { onScreen($0) }
                break
            }
            springboard.swipeLeft()
        }
        guard let icon else {
            print(springboard.debugDescription)
            return false
        }
        // The menu item reads "{title}, {subtitle}".
        let action = springboard.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title + ",")).firstMatch
        for _ in 0..<2 where !action.exists {
            icon.press(forDuration: 1.5)
            _ = action.waitForExistence(timeout: 5)
        }
        guard action.exists else {
            print(springboard.debugDescription)
            return false
        }
        action.tap()
        return true
    }

    /// Launches without a reset and returns the seconds until the terminal is Live (nil if it never is).
    private func relaunchUntilLive(_ extra: [String] = scripted) -> (shownWithoutTap: Bool, listHidden: Bool, seconds: Double?) {
        app.terminate()
        app.launchArguments = extra
        let start = Date()
        app.launch()
        let shown = terminal(Self.session).waitForExistence(timeout: 15)
        let listHidden = !app.navigationBars["Macs"].exists
        let isLive = live.waitForExistence(timeout: 15)
        return (shown, listHidden, isLive ? Date().timeIntervalSince(start) : nil)
    }

    private func seconds(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "never" }

    func testQ1_ColdLaunchReopensLastSession() {
        openSession()
        let result = relaunchUntilLive()
        let ok = result.shownWithoutTap && result.listHidden && (result.seconds ?? 99) <= 10
        report("Q1", ok ? "pass" : "fail",
               "terminal shown with no tap \(result.shownWithoutTap), host list not on top \(result.listHidden), launch to Live \(seconds(result.seconds)) s (Simulator)")
        XCTAssertTrue(ok)
    }

    func testQ2_BackToListThenLaunchShowsList() {
        openSession()
        let backOnList = backToList()
        app.terminate()
        app.launchArguments = Self.scripted
        app.launch()
        let list = app.navigationBars["Macs"].waitForExistence(timeout: 15)
        let noTerminal = !terminal(Self.session).exists
        let ok = backOnList && list && noTerminal
        report("Q2", ok ? "pass" : "fail", "back on the list \(backOnList); after relaunch the list shows \(list), no terminal \(noTerminal)")
        XCTAssertTrue(ok)
    }

    /// Back to the list first, so only the quick action can open the session at launch.
    func testQ3_QuickActionColdLaunch() {
        openSession(["-uitest-sticky"] + Self.scripted)
        let backOnList = backToList()
        app.terminate()
        let chosen = chooseQuickAction(Self.session)
        let shown = terminal(Self.session).waitForExistence(timeout: 15)
        let isLive = live.waitForExistence(timeout: 15)
        let ok = backOnList && chosen && shown && isLive
        report("Q3", ok ? "pass" : "fail", "list before quit \(backOnList); quick action chosen \(chosen); terminal shown \(shown), Live \(isLive)")
        XCTAssertTrue(ok)
    }

    func testQ4_QuickActionWarm() {
        openSession()
        let backOnList = backToList()
        let chosen = chooseQuickAction(Self.session)
        let shown = terminal(Self.session).waitForExistence(timeout: 15)
        let isLive = live.waitForExistence(timeout: 15)
        let ok = backOnList && chosen && shown && isLive
        report("Q4", ok ? "pass" : "fail", "list, then Home \(backOnList); quick action chosen \(chosen); terminal shown \(shown), Live \(isLive)")
        XCTAssertTrue(ok)
    }

    /// The fast path and a quick action open behind the app lock (CONTEXT D-18, D-19, D-20).
    func testQ5_FastPathBehindCover() {
        let match = Self.scripted + ["-uitest-biometrics", "match"]
        let fail = Self.scripted + ["-uitest-biometrics", "fail"]

        // Lock on through Settings (the scripted match confirms it), then a session left open.
        launch(reset: true, extra: match)
        app.navigationBars["Macs"].buttons["Settings"].tap()
        let toggle = app.switches["settings.lock.toggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        tapWhenReady(toggle.switches.firstMatch)
        let lockOn = waitFor { (toggle.value as? String) == "1" }
        app.buttons["Close Settings"].tap()
        XCTAssertTrue(waitForNonExistence(toggle, timeout: 5))
        openSession(match, reset: false)
        sleep(1)  // let the setting and the history reach cfprefsd before the kill

        // Failed Face ID: the cover stays, the session opened behind it and is not reachable. This launch also keeps
        // `fail` for the quick-action launch at the end.
        app.terminate()
        app.launchArguments = ["-uitest-sticky"] + fail
        app.launch()
        let covered = cover.waitForExistence(timeout: 15)
        let openedBehind = terminal(Self.session).waitForExistence(timeout: 15)
        let liveBehind = live.waitForExistence(timeout: 15)
        let notHittable = !terminal(Self.session).isHittable

        // A match: locked at launch, the cover lifts and the session is Live within 10 s of launch.
        app.terminate()
        app.launchArguments = match
        let start = Date()
        app.launch()
        let lockedAtLaunch = waitFor(10) { lockCount == 1 }
        let lifted = waitForNonExistence(cover, timeout: 10)
        let isLive = live.waitForExistence(timeout: 10)
        let launchToLive = isLive ? Date().timeIntervalSince(start) : nil

        // Warm quick action: leaving the app relocks it, so the cover comes before the session.
        _ = backToList()
        addTypedMac("studio.example")  // the fake Macs keep no cache, so the list (and the quick actions) need it again
        XCTAssertTrue(sessionRow(Self.session).waitForExistence(timeout: 20))
        let before = lockCount
        let warmChosen = chooseQuickAction(Self.session)
        let warmRelocked = waitFor(10) { lockCount == before + 1 }
        let warmLive = terminal(Self.session).waitForExistence(timeout: 15) && live.waitForExistence(timeout: 15)

        // Cold quick action under a failed Face ID: the cover shows first and the session is behind it.
        app.terminate()
        let coldChosen = chooseQuickAction(Self.session)
        let coldCovered = cover.waitForExistence(timeout: 15)
        let coldBehind = terminal(Self.session).waitForExistence(timeout: 15) && !terminal(Self.session).isHittable

        let ok = lockOn && covered && openedBehind && liveBehind && notHittable && lockedAtLaunch && lifted
            && (launchToLive ?? 99) <= 10 && warmChosen && warmRelocked && warmLive && coldChosen && coldCovered && coldBehind
        report("Q5", ok ? "pass" : "fail",
               "lock on \(lockOn); fail: cover \(covered), session opened behind \(openedBehind), Live behind \(liveBehind), not hittable \(notHittable); match: locked at launch \(lockedAtLaunch), cover lifted \(lifted), launch to Live \(seconds(launchToLive)) s; warm quick action \(warmChosen): relocked first \(warmRelocked), Live \(warmLive); cold quick action under fail \(coldChosen): cover \(coldCovered), session behind \(coldBehind)")
        XCTAssertTrue(ok)
    }
}
