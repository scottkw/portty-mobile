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
    private func visible(_ element: XCUIElement, under barTitle: String = "Macs") -> Bool {
        guard element.exists else { return false }
        let window = app.windows.firstMatch.frame
        let bar = app.navigationBars[barTitle].firstMatch.frame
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

    private var compactHeader: XCUIElement { element(labelContains: "Finish setting up") }

    func testFR3_OtherAccountCompact() {
        launchFixture("firstrun-other-account")
        let compact = compactHeader.waitForExistence(timeout: 10)
        let two = waitStep(2, contains: ["Needs attention", "uses a different Tailscale account"])
        finish("FR3", compact && two.ok, "Finish setting up \(compact); step 2 -> \(two.ok ? "Needs attention" : two.label)")
    }

    func testFR4_NotPortty() {
        launchFixture("firstrun-not-portty")
        let three = waitStep(3, contains: ["Needs attention", "didn't answer like a Mac running Portty"])
        let link = app.buttons["Get Portty for Mac"].firstMatch.exists || app.links["Get Portty for Mac"].firstMatch.exists
        finish("FR4", three.ok && link, "step 3 -> \(three.ok ? "Needs attention" : three.label); Get Portty for Mac \(link)")
    }

    func testFR5_NothingSharedPartial() {
        launchFixture("firstrun-nothing-shared")
        let done = (1...3).map { waitStep($0, contains: ["Done"]).ok }
        let four = waitStep(4, contains: ["Needs attention", "Nothing is shared yet"])
        finish("FR5", !done.contains(false) && four.ok, "steps 1-3 Done \(done); step 4 -> \(four.ok ? "Needs attention" : four.label)")
    }

    func testFR6_ReadyLeavesChecklist() {
        var parts: [String] = []
        var ok = true
        for fixture in ["firstrun-ready", "firstrun-desktop-only"] {
            launchFixture(fixture)
            let ready = app.staticTexts[fixture == "firstrun-ready" ? "Ready" : "No shared sessions"].firstMatch
                .waitForExistence(timeout: 10)
            let gone = waitForNonExistence(compactHeader, timeout: 5) && !app.staticTexts["Set up Portty"].exists
            ok = ok && ready && gone
            parts.append("\(fixture): Mac state shown \(ready), checklist gone \(gone)")
        }
        finish("FR6", ok, parts.joined(separator: "; "))
    }

    func testFR7_SettingsHelp() {
        launchFixture("firstrun-ready")
        let ready = app.staticTexts["Ready"].firstMatch.waitForExistence(timeout: 10)
        tapWhenReady(app.navigationBars["Macs"].buttons["Settings"].firstMatch)
        // The sheet opens at the medium detent on iPhone: Help sits below the fold.
        let help = app.buttons["Setup Help"].firstMatch
        _ = app.navigationBars["Settings"].waitForExistence(timeout: 5)
        for _ in 0..<3 where !(help.exists && visible(help, under: "Settings")) { app.swipeUp() }
        tapWhenReady(help)
        let title = app.staticTexts["Set up Portty"].waitForExistence(timeout: 5)
        let steps = (1...4).filter { n in
            for _ in 0..<3 where !step(n).exists { app.swipeUp() }
            return step(n).exists
        }.count
        tapWhenReady(app.navigationBars["Setup Help"].buttons.firstMatch)
        let tryDemo = app.buttons["Try Demo Mode"].firstMatch
        for _ in 0..<3 where !(tryDemo.exists && visible(tryDemo, under: "Settings")) { app.swipeUp() }
        tapWhenReady(tryDemo)
        let settingsGone = waitForNonExistence(app.navigationBars["Settings"], timeout: 5)
        let demo = element("demo.banner").waitForExistence(timeout: 10)
        if demo { tapWhenReady(app.buttons["Exit Demo"].firstMatch) }
        let exited = demo && waitForNonExistence(element("demo.banner"), timeout: 5)
        let ok = ready && title && steps == 4 && settingsGone && demo && exited
        finish("FR7", ok, "Setup Help -> title \(title), steps \(steps) of 4; Try Demo Mode -> Settings gone \(settingsGone), Demo banner \(demo), Exit Demo \(exited)")
    }

    func testFR2_TailscaleConnected() {
        launchFixture("firstrun-online")
        let one = waitStep(1, contains: ["Done", "Connected to your tailnet."])
        finish("FR2", one.ok, "step 1 -> \(one.ok ? "Done" : one.label)")
    }

    // MARK: Dead ends (plan 05-06, STORE-02)

    /// The list cell whose text contains `text`, scrolling down up to four times; lazy lists build off-screen rows late.
    private func cell(containing text: String, timeout: TimeInterval = 5) -> XCUIElement {
        let cell = app.cells.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        if cell.waitForExistence(timeout: timeout) { return cell }
        for _ in 0..<4 where !cell.exists { app.swipeUp() }
        return cell
    }

    private func hasControl(_ title: String, in scope: XCUIElement) -> Bool {
        scope.buttons[title].exists || scope.links[title].exists
    }

    func testDE1_UnreachableOfflineOrAsleep() {
        launchFixture("deadends")
        let row = cell(containing: "offline or asleep")
        let wake = row.exists && row.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Wake for network access")).firstMatch.exists
        let again = hasControl("Check Mac Again", in: row)
        let certain = element(labelContains: "is asleep").exists
        shot("de1-unreachable")
        finish("DE1", row.exists && wake && again && !certain,
               "offline-or-asleep row \(row.exists); Wake for network access \(wake); Check Mac Again \(again); 'is asleep' anywhere \(certain)")
    }

    func testDE2_TailscaleOff() {
        launchFixture("deadends-tailscale-off")
        let row = cell(containing: "Open the Tailscale app and connect")
        let link = hasControl("Get Tailscale", in: row)
        shot("de2-tailscale-off")
        finish("DE2", row.exists && link, "Tailscale off row \(row.exists); Get Tailscale in it \(link)")
    }

    func testDE3_OtherAccountNoRetry() {
        launchFixture("deadends")
        let row = cell(containing: "Sign in to the same account")
        let retry = hasControl("Check Mac Again", in: row)
        finish("DE3", row.exists && !retry, "Other account row \(row.exists); Check Mac Again in it \(retry)")
    }

    func testDE4_NotRunningPortty() {
        launchFixture("deadends")
        let row = cell(containing: "didn't answer like a Mac running Portty")
        let link = hasControl("Get Portty for Mac", in: row)
        finish("DE4", row.exists && link, "Not running Portty row \(row.exists); Get Portty for Mac in it \(link)")
    }

    func testDE5_KeyExpiredAndUnreachable() {
        launchFixture("deadends-key-expired")
        let banner = app.staticTexts["Tailscale key expired"].firstMatch
        let shown = banner.waitForExistence(timeout: 10)
        let replace = app.buttons["Replace Key"].firstMatch.exists
        let row = cell(containing: "offline or asleep")
        let again = hasControl("Check Mac Again", in: row)
        // Stable order: the credential banner above the Mac section.
        let above = shown && row.exists && banner.frame.maxY <= row.frame.minY
        shot("de5-key-expired")
        finish("DE5", shown && replace && row.exists && again && above,
               "banner \(shown); Replace Key \(replace); offline-or-asleep row \(row.exists); Check Mac Again \(again); banner above \(above)")
    }

    func testDE6_NoMacFound() {
        launchFixture("deadends-no-mac-found")
        let title = app.staticTexts["No online Macs found"].firstMatch.waitForExistence(timeout: 10)
        let body = element(labelContains: "runs Portty 2.0 or later").exists
        let buttons = ["Refresh Macs", "Setup Help", "Try Demo Mode"].map { app.buttons[$0].firstMatch.exists }
        shot("de6-no-mac-found")
        // Setup Help is the window's sheet with a Close button.
        tapWhenReady(app.buttons["Setup Help"].firstMatch)
        let help = app.staticTexts["Set up Portty"].waitForExistence(timeout: 5)
        tapWhenReady(app.buttons["Close"].firstMatch)
        let closed = waitForNonExistence(app.staticTexts["Set up Portty"], timeout: 5)
        let ok = title && body && !buttons.contains(false) && help && closed
        finish("DE6", ok, "title \(title); body \(body); Refresh Macs, Setup Help, Try Demo Mode \(buttons); Setup Help sheet \(help), closed \(closed)")
    }
}
