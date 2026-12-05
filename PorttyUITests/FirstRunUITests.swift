import XCTest

/// Plan 05-05: the first-run checklist (STORE-01) against Debug fixtures (`-uitest-fixture`), no Mac and no network.
/// `UI_NO_MAC=1 scripts/ui-sim.sh both -only-testing:PorttyUITests/FirstRunUITests`.
final class FirstRunUITests: PorttyUITestCase {
    private func launchFixture(_ name: String) {
        launch(reset: true, extra: ["-uitest-fixture", name])
    }

    private func step(_ n: Int) -> XCUIElement { element("checklist.step\(n)").firstMatch }

    /// Waits for step `n`'s label to contain every text; returns the last label seen.
    private func waitStep(_ n: Int, contains texts: [String], timeout: TimeInterval = 10) -> (ok: Bool, label: String) {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            let label = step(n).exists ? step(n).label : ""
            if texts.allSatisfy(label.contains) { return (true, label) }
            usleep(250_000)
        } while Date() < deadline
        return (false, step(n).exists ? step(n).label : "missing")
    }

    /// On screen without scrolling: inside the window and below the navigation bar.
    private func visible(_ element: XCUIElement) -> Bool {
        guard element.exists else { return false }
        let window = app.windows.firstMatch.frame
        let bar = app.navigationBars["Macs"].firstMatch.frame
        return window.contains(element.frame) && element.frame.minY >= bar.maxY - 1
    }

    private func finish(_ row: String, _ ok: Bool, _ detail: String) {
        report(row, ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func testFR1_FreshInstallChecklist() {
        launchFixture("firstrun-offline")
        let title = app.staticTexts["Set up Portty"].waitForExistence(timeout: 10)
        let one = waitStep(1, contains: ["Step 1 of 4", "Needs attention"])
        let getTailscale = app.buttons["Get Tailscale"].firstMatch.exists || app.links["Get Tailscale"].firstMatch.exists
        // Bordered list buttons report isHittable false on iOS 26 (like glass toolbar buttons): check the frame instead.
        let add = app.buttons["Add a Mac"].firstMatch
        let demo = app.buttons["Try Demo Mode"].firstMatch
        let onScreen = visible(add) && visible(demo)
        shot("fr1-checklist")
        let rest = (2...4).map { n in
            if !step(n).exists { app.swipeUp() }
            return waitStep(n, contains: ["Step \(n) of 4", "Not checked yet"], timeout: 2).ok
        }
        let ok = title && one.ok && getTailscale && !rest.contains(false) && onScreen
        finish("FR1", ok, "title \(title); step 1 \(one.ok); Get Tailscale \(getTailscale); steps 2-4 \(rest); Add a Mac and Try Demo Mode hittable \(onScreen)")
    }

    func testFR2_TailscaleConnected() {
        launchFixture("firstrun-online")
        let one = waitStep(1, contains: ["Done", "Connected to your tailnet."])
        finish("FR2", one.ok, "step 1 -> \(one.ok ? "Done" : one.label)")
    }
}
