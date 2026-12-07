import XCTest

/// Plan 07-01: the App Review build, as a reviewer meets it (STORE-04). Runs only against the AppStore configuration on a
/// freshly erased Simulator (`scripts/review-path-sim.sh`), launched with no argument at all: that build ignores every
/// -uitest- argument, and a clean state comes from the erased device. Nothing here reaches a Mac or the network.
final class ReleaseComplianceUITests: PorttyUITestCase {
    private var banner: XCUIElement { element("demo.banner") }
    private var window: CGRect { app.windows.firstMatch.frame }

    private func launchFresh() {
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(app.navigationBars["Macs"].waitForExistence(timeout: 20), "no first screen")
    }

    private func labelled(_ label: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label))
    }

    /// Fully inside the window. isHittable is unreliable on iOS 26 list rows, so judge by the frame.
    private func onScreen(_ element: XCUIElement) -> Bool {
        element.exists && !element.frame.isEmpty && window.contains(element.frame)
    }

    /// RC1: Settings shows the privacy policy link and no Diagnostics row (Guideline 5.1.1(i), 2.3.1).
    func testRC1_PrivacyLinkNoDiagnostics() {
        launchFresh()
        tapWhenReady(app.buttons["Settings"].firstMatch)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), "Settings never opened")
        let policy = labelled("Privacy Policy").firstMatch
        var swipes = 0
        while !onScreen(policy), swipes < 12 {
            app.swipeUp()
            swipes += 1
        }
        let linkShown = onScreen(policy)
        app.swipeUp()  // the very bottom: nothing hides below the licences row
        app.swipeUp()
        let licencesShown = labelled("Acknowledgements").firstMatch.exists
        let diagnostics = labelled("Diagnostics").count
        let ok = linkShown && licencesShown && diagnostics == 0
        let detail = "Privacy Policy on screen \(linkShown), Acknowledgements \(licencesShown), Diagnostics rows \(diagnostics)"
        report("RC1", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// RC2: the reviewer's path. Try Demo Mode on the first screen, then the host list, a session, the desktop, Exit Demo.
    func testRC2_ReviewerPathDemoMode() {
        launchFresh()
        let tryDemo = app.buttons["Try Demo Mode"].firstMatch
        XCTAssertTrue(tryDemo.waitForExistence(timeout: 10), "no Try Demo Mode on the first screen")
        let reachable = onScreen(tryDemo)
        tryDemo.tap()
        let bannerShown = banner.waitForExistence(timeout: 10)
        let desktopRow = app.buttons["Desktop, demo-studio"].firstMatch
        let listed = sessionRow("shell").waitForExistence(timeout: 20) && desktopRow.waitForExistence(timeout: 20)

        tapWhenReady(sessionRow("shell"), timeout: 20)
        let session = terminal("shell").waitForExistence(timeout: 20) && element(labelContains: "· Live").waitForExistence(timeout: 20)
        backToMacs()

        tapWhenReady(desktopRow, timeout: 20)
        let status = element("desktop.status")
        let deadline = Date().addingTimeInterval(15)
        while !(status.exists && status.label == "Desktop · Live"), Date() < deadline { usleep(250_000) }
        let desktop = status.exists && status.label == "Desktop · Live"

        if !isPad { tapWhenReady(app.buttons["BackButton"].firstMatch) }
        tapWhenReady(app.buttons["Exit Demo"].firstMatch)
        let exited = waitForNonExistence(banner, timeout: 5) && app.buttons["Try Demo Mode"].firstMatch.waitForExistence(timeout: 10)

        let ok = reachable && bannerShown && listed && session && desktop && exited
        let detail = "first screen reachable \(reachable), banner \(bannerShown), sessions and Desktop listed \(listed), "
            + "session Live \(session), desktop Live \(desktop), Exit Demo back to the first screen \(exited)"
        report("RC2", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }
}
