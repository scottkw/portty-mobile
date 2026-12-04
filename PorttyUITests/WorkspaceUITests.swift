import XCTest

/// Plan 04-01: the window's workspace (sidebar beside the open surface, the compact stack, restoration). Runs
/// against the app's fake Macs (`-uitest-scripted`, names under .example), so it needs no shared session on the real
/// Mac: `UI_NO_MAC=1 scripts/ui-sim.sh both -only-testing:PorttyUITests/WorkspaceUITests`.
final class WorkspaceUITests: PorttyUITestCase {
    static let scripted = ["-uitest-scripted"]
    static let mac = "studio.example"
    static let session = "shell"

    private var live: XCUIElement { element(labelContains: "· Live") }

    /// Launch clean, add the fake Mac, and open its session.
    private func openSession(_ session: String = session, on mac: String = mac) {
        launch(reset: true, extra: Self.scripted)
        addTypedMac(mac)
        tapWhenReady(sessionRow(session), timeout: 20)
        XCTAssertTrue(terminal(session).waitForExistence(timeout: 20), "terminal missing")
    }

    func testW1_SidebarOpensSessionAndRestores() throws {
        guard isPad else { throw XCTSkip("iPad only: the sidebar exists at regular width") }
        launch(reset: true, extra: Self.scripted)
        let sidebar = element("workspace.sidebar")
        let placeholderAtLaunch = element("workspace.placeholder").waitForExistence(timeout: 5)
        let sidebarAtLaunch = sidebar.exists
        addTypedMac(Self.mac)
        tapWhenReady(sessionRow(Self.session), timeout: 20)
        let liveInDetail = live.waitForExistence(timeout: 20) && terminal(Self.session).exists
        let sidebarKept = sidebar.exists
        shot("w1-sidebar-live")

        XCUIDevice.shared.press(.home)
        sleep(3)  // SwiftUI saves scene state on background
        app.terminate()
        launch(reset: false, extra: Self.scripted)
        let restored = terminal(Self.session).waitForExistence(timeout: 20)
        let liveAgain = live.waitForExistence(timeout: 20)
        shot("w1-restored")

        let ok = placeholderAtLaunch && sidebarAtLaunch && liveInDetail && sidebarKept && restored && liveAgain
        let detail = "at launch placeholder \(placeholderAtLaunch), sidebar \(sidebarAtLaunch); tap row -> Live in detail \(liveInDetail), sidebar kept \(sidebarKept); relaunch -> terminal restored \(restored), Live again \(liveAgain)"
        report("W1", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func testW2_CompactStackUnchanged() throws {
        guard !isPad else { throw XCTSkip("iPhone only: compact width keeps the Phase 2 stack") }
        launch(reset: true, extra: Self.scripted)
        addTypedMac(Self.mac)
        let noSidebar = !element("workspace.sidebar").exists
        let macsBar = app.navigationBars["Macs"]
        // The large title sits in the bar's own static text, taller than an inline title.
        let largeTitle = macsBar.staticTexts["Macs"].frame.height > 30 || macsBar.frame.height > 90
        tapWhenReady(sessionRow(Self.session), timeout: 20)
        let pushed = terminal(Self.session).waitForExistence(timeout: 20) && live.waitForExistence(timeout: 20)
        let back = app.navigationBars.buttons.matching(NSPredicate(format: "label == 'Macs' OR identifier == 'BackButton'")).firstMatch
        tapWhenReady(back)
        let popped = macsBar.waitForExistence(timeout: 5) && waitForNonExistence(terminal(Self.session), timeout: 5)
        let ok = noSidebar && largeTitle && pushed && popped
        let detail = "no sidebar \(noSidebar); large title Macs \(largeTitle); row pushes Live terminal \(pushed); back returns to Macs \(popped)"
        report("W2", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// The fake Mac fails the connection on any grid claim and refuses every later dial, so a claim leaves the session
    /// on Reconnecting..., never Live again (CONTEXT D-06).
    func testW3_RotationKeepsSessionAndGrid() throws {
        guard isPad else { throw XCTSkip("iPad only: the session in the detail column") }
        openSession()
        XCTAssertTrue(live.waitForExistence(timeout: 20), "never Live")
        var sawReconnecting = false
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            let until = Date().addingTimeInterval(5)
            while Date() < until {
                if element(labelContains: "Reconnecting...").exists { sawReconnecting = true }
                usleep(250_000)
            }
        }
        shot("w3-after-rotation")
        let stillLive = live.exists
        let kept = terminal(Self.session).exists && element("workspace.sidebar").exists
        // Control: an explicit claim (Fit to Screen, sent to the fake Mac only) must show Reconnecting..., or the check
        // above proves nothing.
        tapWhenReady(app.buttons["Terminal Options"])
        tapWhenReady(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Fit to Screen")).firstMatch)
        let claimCaught = element(labelContains: "Reconnecting...").waitForExistence(timeout: 10)
        let ok = !sawReconnecting && stillLive && kept && claimCaught
        let detail = "rotate landscape and back: Reconnecting... seen \(sawReconnecting); still Live \(stillLive); terminal and sidebar kept \(kept); control: Fit to Screen claim -> Reconnecting... \(claimCaught)"
        report("W3", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// The attic fake Mac turns sharing off after the session opens (stands in for an unshare on the real Mac).
    func testW4_BackToMacsShowsPlaceholder() throws {
        guard isPad else { throw XCTSkip("iPad only: the placeholder is the regular-width detail") }
        openSession("tools", on: "attic.example")
        let ended = app.staticTexts["Sharing was turned off"].waitForExistence(timeout: 40)
        tapWhenReady(app.buttons["Back to Macs"])
        let placeholder = element("workspace.placeholder").waitForExistence(timeout: 5)
        let sidebar = element("workspace.sidebar").exists
        let terminalGone = waitForNonExistence(terminal("tools"), timeout: 5)
        shot("w4-placeholder")
        let ok = ended && placeholder && sidebar && terminalGone
        let detail = "Sharing was turned off shown \(ended); Back to Macs -> placeholder \(placeholder), sidebar kept \(sidebar), terminal gone \(terminalGone)"
        report("W4", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    private var windowCount: Int {
        // Every connected window is in the tree, each with its own copy of the shared count.
        Int(element("workspace.windowCount").firstMatch.value as? String ?? "") ?? -1
    }

    /// How many windows show the session's terminal and how many say Live.
    private func liveTerminals(_ session: String) -> (terminals: Int, live: Int) {
        let all = app.descendants(matching: .any)
        return (all.matching(identifier: "\(session) terminal").count,
                all.matching(NSPredicate(format: "label CONTAINS %@", "· Live")).count)
    }

    private func waitForLiveTerminals(_ session: String, _ expected: Int, timeout: TimeInterval = 20) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let now = liveTerminals(session)
            if now.terminals >= expected && now.live >= expected { return true }
            usleep(500_000)
        }
        return false
    }

    private func waitForWindowCount(_ expected: Int, timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if windowCount == expected { return true }
            usleep(250_000)
        }
        return windowCount == expected
    }

    private func openInNewWindow(_ row: XCUIElement) {
        XCTAssertTrue(row.waitForExistence(timeout: 10), "row missing")
        row.press(forDuration: 1.2)
        tapWhenReady(app.buttons["Open in New Window"])
    }

    /// CONTEXT D-02, D-04: a new window per request, even for the session already open here (a second viewer).
    func testW5_OpenInNewWindow() throws {
        guard isPad else { throw XCTSkip("iPad only: iPhone has one window") }
        openSession()
        XCTAssertTrue(live.waitForExistence(timeout: 20), "never Live")
        let base = windowCount
        openInNewWindow(sessionRow(Self.session))
        let second = waitForWindowCount(base + 1)
        let secondCount = windowCount
        let secondLive = waitForLiveTerminals(Self.session, 2)
        shot("w5-second-window")
        openInNewWindow(sessionRow(Self.session))
        let third = waitForWindowCount(base + 2)
        let thirdCount = windowCount
        let thirdLive = waitForLiveTerminals(Self.session, 3)
        let noToast = !element("toast.text").exists
        shot("w5-third-window")
        let ok = base >= 1 && second && secondLive && third && thirdLive && noToast
        let detail = "windows at start \(base); Open in New Window -> \(secondCount), 2 Live terminals \(secondLive); again on the same session -> \(thirdCount), 3 Live terminals \(thirdLive) (seen \(liveTerminals(Self.session))); no refusal toast \(noToast)"
        report("W5", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// CONTEXT D-05: after relaunch each restored window re-mints and reconnects to its own surface. iOS reconnects
    /// only foreground scenes, so the window count after relaunch is recorded, not asserted above 1.
    func testW6_SeveralWindowsRestore() throws {
        guard isPad else { throw XCTSkip("iPad only: several windows") }
        openSession()
        XCTAssertTrue(live.waitForExistence(timeout: 20), "never Live")
        let base = windowCount
        openInNewWindow(sessionRow(Self.session))
        let two = waitForWindowCount(base + 1) && waitForLiveTerminals(Self.session, 2)
        XCUIDevice.shared.press(.home)
        sleep(3)  // SwiftUI saves scene state on background
        app.terminate()
        launch(reset: false, extra: Self.scripted)
        let restored = terminal(Self.session).waitForExistence(timeout: 20)
        let liveAgain = live.waitForExistence(timeout: 20)
        let sidebar = element("workspace.sidebar").exists
        let after = windowCount
        shot("w6-restored")
        let ok = two && restored && liveAgain && sidebar
        let detail = "two windows on the session before relaunch \(two); relaunch -> terminal restored \(restored), Live with no tap \(liveAgain), sidebar visible \(sidebar); windows connected after relaunch \(after)"
        report("W6", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// UI-SPEC Sidebar and windows: the window title is Macs with nothing open, then the session name. The DEBUG
    /// element reads back UIScene.title from the scene itself; XCUITest's own window label is recorded alongside.
    func testW7_WindowTitleFollowsSurface() throws {
        guard isPad else { throw XCTSkip("iPad only: titles label windows in Stage Manager and the switcher") }
        launch(reset: true, extra: Self.scripted)
        let title = element("workspace.windowTitle").firstMatch
        let before = title.waitForExistence(timeout: 5) ? title.value as? String ?? "" : "<missing>"
        let windowLabelBefore = app.windows.firstMatch.label
        addTypedMac(Self.mac)
        tapWhenReady(sessionRow(Self.session), timeout: 20)
        XCTAssertTrue(live.waitForExistence(timeout: 20), "never Live")
        var after = ""
        let deadline = Date().addingTimeInterval(5)
        repeat {
            after = title.value as? String ?? ""
            if after == Self.session { break }
            usleep(250_000)
        } while Date() < deadline
        let windowLabelAfter = app.windows.firstMatch.label
        let ok = before == "Macs" && after == Self.session
        let detail = "scene title with nothing open '\(before)', after opening the session '\(after)'; XCUITest window label '\(windowLabelBefore)' then '\(windowLabelAfter)'"
        report("W7", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }
}
