import XCTest

/// Plan 04-08: the desktop in the workspace (detail column, rotation, its own window, restore, iPhone last surface).
/// Runs against this Mac's desktop through scripts/ui-sim.sh (it passes the name as PORTTY_UI_MAC; the Mac needs
/// Always-available desktop on, which no test changes):
/// `scripts/ui-sim.sh both -only-testing:PorttyUITests/DesktopWorkspaceUITests`.
///
/// SAFETY: the test Mac is the developer's own Mac. Presence and state only: no tap, drag, swipe, pinch or typing on
/// "desktop.stage" or the web view, no key row, no Send Keys, no clipboard. Taps go to host list rows, native menus
/// (View Only) and Don't Unlock, which sends nothing. No screenshot is taken (it would hold the Mac's screen).
final class DesktopWorkspaceUITests: PorttyUITestCase {
    private var mac: String { env("PORTTY_UI_MAC") }

    private var desktopRow: XCUIElement {
        app.buttons["Desktop, \(mac.split(separator: ".").first ?? "")"].firstMatch
    }

    private var status: XCUIElement { app.staticTexts["desktop.status"].firstMatch }

    private static func isLive(_ label: String) -> Bool {
        label.hasPrefix("Desktop · Live") || label.hasPrefix("Desktop · Locked")
    }

    /// A locked Mac presents the unlock sheet once; Don't Unlock closes it and sends nothing to the Mac.
    private func closeUnlockSheet() {
        let dont = app.buttons["Don't Unlock"].firstMatch
        guard dont.exists else { return }
        dont.tap()
        _ = waitForNonExistence(dont, timeout: 3)
    }

    /// Live, or Locked on a locked Mac, within `seconds`.
    private func waitForLive(_ seconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            // Read first: closing the sheet takes up to 3 s, which would count against DW3's budget.
            if status.exists, Self.isLive(status.label) {
                // On a locked Mac the sheet presents itself just after Locked shows and would swallow the next tap.
                if status.label.hasPrefix("Desktop · Locked"), app.buttons["Don't Unlock"].firstMatch.waitForExistence(timeout: 3) {
                    closeUnlockSheet()
                }
                return true
            }
            closeUnlockSheet()
            usleep(250_000)
        }
        dumpIdentifiers()
        return false
    }

    /// Identifiers only, for a failed run: app-chosen strings, never a Mac name.
    private func dumpIdentifiers() {
        // One snapshot: the live picture changes the tree between element-by-element queries.
        func walk(_ node: any XCUIElementSnapshot) -> [String] {
            (node.identifier.isEmpty ? [] : [node.identifier]) + node.children.flatMap(walk)
        }
        let ids = (try? app.snapshot()).map(walk) ?? []
        print("visible identifiers: \(ids.joined(separator: ", "))")
    }

    private var lastStatus: String { status.exists ? status.label : "no status" }

    /// Reset launch, add this Mac, and tap its Desktop row in the list (never the stage). False with a report line
    /// when the row never shows.
    private func openDesktop(_ row: String) -> Bool {
        launch(reset: true)
        addTypedMac(mac)
        guard desktopRow.waitForExistence(timeout: 20) else {
            let detail = "Always-available desktop is off on the test Mac (no Desktop row within 20 s)"
            report(row, "fail", detail)
            XCTFail(detail)
            return false
        }
        desktopRow.tap()
        return true
    }

    /// Desktop Options > View Only, a native menu item that is local to this device.
    private func setViewOnly() {
        guard status.exists, !status.label.hasSuffix("View Only") else { return }
        let item = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@ AND NOT (identifier BEGINSWITH 'desktop.keyrow')", "View Only")).firstMatch
        // A tap while the unlock sheet is still going away can be dropped: open the menu once more if needed.
        for _ in 0..<2 where !item.exists {
            tapWhenReady(app.buttons["desktop.options"].firstMatch)
            _ = item.waitForExistence(timeout: 3)
        }
        tapWhenReady(item)
        let deadline = Date().addingTimeInterval(3)
        while !status.label.hasSuffix("View Only"), Date() < deadline { usleep(250_000) }
    }

    /// CONTEXT D-01, D-06: the desktop opens in the detail column beside the sidebar and stays live through rotation
    /// with no Connecting card and no Reconnecting banner.
    func testDW1_DesktopInSidebarSurvivesRotation() throws {
        guard isPad else { throw XCTSkip("iPad only: the desktop in the detail column") }
        guard openDesktop("DW1") else { return }
        let live = waitForLive(40)
        let sidebar = element("workspace.sidebar").exists
        if live { setViewOnly() }
        let viewOnly = lastStatus.hasSuffix("View Only")
        var sawConnecting = false
        var sawReconnecting = false
        var leftLive = false
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            let until = Date().addingTimeInterval(6)
            while Date() < until {
                if element(labelContains: "Connecting to ").exists { sawConnecting = true }
                if element(labelContains: "Reconnecting...").exists { sawReconnecting = true }
                if !Self.isLive(lastStatus) { leftLive = true }
                usleep(250_000)
            }
        }
        let stillLive = Self.isLive(lastStatus)
        let sidebarKept = element("workspace.sidebar").exists
        let ok = live && sidebar && viewOnly && !sawConnecting && !sawReconnecting && !leftLive && stillLive && sidebarKept
        let detail = "row -> \(live ? "Live in the detail" : "not Live within 40 s (\(lastStatus))"), sidebar \(sidebar), View Only \(viewOnly); rotate landscape and back: Connecting card seen \(sawConnecting), Reconnecting... seen \(sawReconnecting), left Live \(leftLive); still Live \(stillLive), sidebar kept \(sidebarKept)"
        report("DW1", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// How many windows' status lines read Live (or Locked).
    private var liveCount: Int {
        app.staticTexts.matching(identifier: "desktop.status").allElementsBoundByIndex.filter { Self.isLive($0.label) }.count
    }

    private func poll(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            closeUnlockSheet()
            if condition() { return true }
            usleep(250_000)
        } while Date() < deadline
        return false
    }

    /// CONTEXT D-02, D-05: the Desktop row opens in a new window that goes Live, and after a relaunch the visible
    /// window shows the desktop and reaches Live with no tap. In the iPad's full-screen windowing the new window takes
    /// the screen and the old one goes to the background, where its desktop suspends (D-05) and reads Connecting...
    /// until it comes back; so the new window is the one Live status line out of two.
    func testDW2_DesktopNewWindowAndRestore() throws {
        guard isPad else { throw XCTSkip("iPad only: iPhone has one window") }
        guard openDesktop("DW2") else { return }
        let firstLive = waitForLive(40)
        let base = windowCount
        desktopRow.press(forDuration: 1.2)
        tapWhenReady(app.buttons["Open in New Window"].firstMatch)
        let newWindow = poll(10) { windowCount == base + 1 }
        let windows = windowCount
        let statuses = { self.app.staticTexts.matching(identifier: "desktop.status").count }
        let newLive = poll(40) { statuses() == 2 && liveCount >= 1 }
        let seen = "\(liveCount) of \(statuses())"

        XCUIDevice.shared.press(.home)
        sleep(3)  // SwiftUI saves scene state on background
        app.terminate()
        launch(reset: false)
        let shown = status.waitForExistence(timeout: 20)
        let liveAgain = waitForLive(40)
        let ok = firstLive && newWindow && newLive && shown && liveAgain
        let detail = "first window Live \(firstLive); Open in New Window -> windows \(base) to \(windows) (\(newWindow)), Live status lines \(seen) (new window Live \(newLive)); relaunch -> desktop shown with no tap \(shown), Live \(liveAgain) (\(lastStatus))"
        report("DW2", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// CONTEXT D-18, QUICK-01: the iPhone reopens the desktop it was left on at launch and reaches Live within 10 s.
    /// The budget is the app's own measure, process start to the first video frame (LaunchTiming's log line, read by
    /// the launchms request); the test's stopwatch also counts XCUITest's launch overhead and is only reported.
    func testDW3_DesktopLastSurfaceFast() throws {
        guard !isPad else { throw XCTSkip("iPhone only: the last surface at launch") }
        guard openDesktop("DW3") else { return }
        let firstLive = waitForLive(40)
        app.terminate()
        app.launchArguments = []
        let start = Date()
        app.launch()
        let shown = status.waitForExistence(timeout: 15)
        let listHidden = !app.navigationBars["Macs"].exists
        let live = waitForLive(15)
        let seconds = Date().timeIntervalSince(start)
        sleep(2)  // the unified log can lag the frame by a moment
        // Only a line logged since this relaunch counts (DW2's relaunch logs the same line).
        let ms = Int(mac("launchms \(Int(start.timeIntervalSince1970))", timeout: 60)) ?? -1
        let ok = firstLive && shown && listHidden && live && (0...10_000).contains(ms)
        let detail = "first open Live \(firstLive); relaunch -> desktop shown with no tap \(shown), list not on top \(listHidden), \(live ? String(format: "Live after %.1f s on the test's stopwatch", seconds) : "not Live within 15 s (\(lastStatus))"); app launch to first frame \(ms >= 0 ? "\(ms) ms" : "not logged") (Simulator)"
        report("DW3", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }
}
