import XCTest

/// Plan 04-07: the iPhone quick check (QUICK-01, QUICK-02). Runs against the fake Mac `studio` (`-uitest-scripted`),
/// so no key reaches the real Mac: `UI_NO_MAC=1 scripts/ui-sim.sh iphone -only-testing:PorttyUITests/QuickCheckUITests`.
/// The timings are a Simulator early signal; the 10 s gate is the physical iPhone in plan 04-13.
final class QuickCheckUITests: PorttyUITestCase {
    private static let session = "shell"
    private static let scripted = ["-uitest-scripted"]

    private var live: XCUIElement { element(labelContains: "· Live") }

    override func setUp() {
        super.setUp()
        if isPad { XCTSkip("iPhone rows") }
    }

    private func openSession() {
        launch(reset: true, extra: Self.scripted)
        addTypedMac("studio.example")
        tapWhenReady(sessionRow(Self.session), timeout: 20)
        XCTAssertTrue(terminal(Self.session).waitForExistence(timeout: 20), "terminal missing")
        XCTAssertTrue(live.waitForExistence(timeout: 20), "never Live")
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

    func testQ1_ColdLaunchReopensLastSession() {
        openSession()
        let result = relaunchUntilLive()
        let seconds = result.seconds.map { String(format: "%.1f", $0) } ?? "never"
        let ok = result.shownWithoutTap && result.listHidden && (result.seconds ?? 99) <= 10
        report("Q1", ok ? "pass" : "fail",
               "terminal shown with no tap \(result.shownWithoutTap), host list not on top \(result.listHidden), launch to Live \(seconds) s (Simulator)")
        XCTAssertTrue(ok)
    }

    func testQ2_BackToListThenLaunchShowsList() {
        openSession()
        // The system back button of the compact stack.
        tapWhenReady(app.navigationBars.buttons.element(boundBy: 0))
        let backOnList = app.navigationBars["Macs"].waitForExistence(timeout: 5)
        app.terminate()
        app.launchArguments = Self.scripted
        app.launch()
        let list = app.navigationBars["Macs"].waitForExistence(timeout: 15)
        let noTerminal = !terminal(Self.session).exists
        let ok = backOnList && list && noTerminal
        report("Q2", ok ? "pass" : "fail", "back on the list \(backOnList); after relaunch the list shows \(list), no terminal \(noTerminal)")
        XCTAssertTrue(ok)
    }
}
