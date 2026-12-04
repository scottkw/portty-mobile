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
            closeUnlockSheet()
            if status.exists, Self.isLive(status.label) { return true }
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
        tapWhenReady(app.buttons["desktop.options"].firstMatch)
        tapWhenReady(app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@ AND NOT (identifier BEGINSWITH 'desktop.keyrow')", "View Only")).firstMatch)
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
}
