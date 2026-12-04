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
}
