import XCTest

/// Plan 05-01: the Demo Mode terminal tour (STORE-03). No Mac, no tailnet and no network: the demo Macs are built into
/// the app. `UI_NO_MAC=1 scripts/ui-sim.sh both -only-testing:PorttyUITests/DemoModeUITests`.
final class DemoModeUITests: PorttyUITestCase {
    private var banner: XCUIElement { element("demo.banner") }

    /// Starts in Demo Mode through the Debug launch argument (DM1 covers the visible entry).
    private func launchDemo() {
        launch(reset: true, extra: ["-uitest-demo"])
        XCTAssertTrue(banner.waitForExistence(timeout: 10), "no Demo Mode banner")
    }

    private func openSession(_ session: String) {
        tapWhenReady(sessionRow(session), timeout: 20)
        XCTAssertTrue(terminal(session).waitForExistence(timeout: 20), "terminal missing")
        XCTAssertTrue(element(labelContains: "· Live").waitForExistence(timeout: 20), "never Live")
        sleep(1)  // past the replay grace
    }

    /// Opens Find in Scrollback, types `query` and waits for the count to read `expected`; returns the last count.
    private func find(_ query: String, expect expected: String = "1 of 1", timeout: TimeInterval = 10) -> String {
        tapWhenReady(app.navigationBars.buttons["Find in Scrollback"].firstMatch)
        let field = app.textFields.matching(NSPredicate(format: "label == %@ OR placeholderValue == %@",
                                                        "Find in scrollback", "Find in scrollback")).firstMatch
        tapWhenReady(field)
        field.typeText(query)
        let count = app.staticTexts["find.count"].firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if count.exists && count.label == expected { return expected }
            usleep(250_000)
        }
        return count.exists ? count.label : "no count"
    }

    func testDM1_TryDemoFromEmptyList() {
        launch(reset: true)
        tapWhenReady(app.buttons["Try Demo Mode"])
        let bannerShown = banner.waitForExistence(timeout: 10)
        let studioShown = element(labelContains: "demo-studio").waitForExistence(timeout: 10)
        XCTAssertTrue(bannerShown && studioShown, "banner \(bannerShown), demo-studio \(studioShown)")
        shot("dm1-demo-list")
        openSession("shell")
        typeInTerminal("help\n")
        let count = find("Commands in Demo Mode")
        shot("dm1-help")
        let ok = count == "1 of 1"
        let detail = "Try Demo Mode -> banner and demo-studio; shell help -> find count \"\(count)\""
        report("DM1", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }
}
