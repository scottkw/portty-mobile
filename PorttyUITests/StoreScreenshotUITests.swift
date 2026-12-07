import XCTest

/// Plan 07-03 (STORE-05): the App Store screenshots, captured in Demo Mode only (no Mac, no tailnet, no network).
/// Run through scripts/store-shots.sh, which sets PORTTY_UI_SHOTS (a staging folder) and PORTTY_BANNED (the product
/// names that must never appear on screen). Each scene starts from a clean launch (`-uitest-reset`, so the app lock is
/// off) and enters Demo Mode through the real Try Demo Mode button. No scene opens Settings.
@MainActor
final class StoreScreenshotUITests: PorttyUITestCase {
    override func tearDown() {
        if isPad { XCUIDevice.shared.orientation = .portrait }
    }

    /// Clean start, then the first screen's Try Demo Mode button, then the demo host list.
    private func enterDemo() {
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        launch(reset: true)
        tapWhenReady(app.buttons["Try Demo Mode"], timeout: 20)
        XCTAssertTrue(element("demo.banner").waitForExistence(timeout: 10), "no Demo Mode banner")
        XCTAssertTrue(element(labelContains: "demo-studio").waitForExistence(timeout: 10), "no demo-studio")
        XCTAssertTrue(app.buttons["Desktop, demo-studio"].firstMatch.waitForExistence(timeout: 10), "no Desktop row")
        XCTAssertTrue(sessionRow("build").waitForExistence(timeout: 10), "no demo sessions")
    }

    private func openSession(_ session: String) {
        tapWhenReady(sessionRow(session), timeout: 20)
        XCTAssertTrue(terminal(session).waitForExistence(timeout: 20), "terminal missing")
        XCTAssertTrue(element(labelContains: "· Live").waitForExistence(timeout: 20), "never Live")
        sleep(2)  // past the replay grace
    }

    private func openDesktop() {
        tapWhenReady(app.buttons["Desktop, demo-studio"].firstMatch, timeout: 20)
        let status = element("desktop.status")
        let deadline = Date().addingTimeInterval(20)
        while !(status.exists && status.label == "Desktop · Live"), Date() < deadline { usleep(250_000) }
        XCTAssertTrue(status.exists && status.label == "Desktop · Live", "demo desktop never Live")
        sleep(3)  // the page draws the demo desktop after the status flips
    }

    /// Fails the scene if anything that must never reach the store is on screen, then writes `<name>.png`.
    private func capture(_ name: String) {
        XCTAssertFalse(element(labelContains: "Diagnostics").exists, "Diagnostics on screen")
        XCTAssertFalse(element("lock.cover").exists, "lock cover on screen")
        XCTAssertFalse(element("privacy.cover").exists, "privacy cover on screen")
        let banned = env("PORTTY_BANNED").split(separator: ",").map { NSRegularExpression.escapedPattern(for: String($0)) }
        if !banned.isEmpty {
            let regex = "(?is).*\\b(\(banned.joined(separator: "|")))\\b.*"
            let hit = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", regex)).count
            XCTAssertEqual(hit, 0, "a banned product name is on screen")
        }
        let dir = env("PORTTY_UI_SHOTS")
        XCTAssertFalse(dir.isEmpty, "PORTTY_UI_SHOTS not set")
        let data = XCUIScreen.main.screenshot().pngRepresentation
        XCTAssertNoThrow(try data.write(to: URL(fileURLWithPath: dir).appending(path: "\(name).png")))
    }

    private func scene(_ row: String, _ name: String) {
        capture(name)
        report(row, "pass", name)
    }

    // MARK: iPhone (portrait)

    func testS01_DemoHostList() throws {
        guard !isPad else { throw XCTSkip("iPhone only") }
        enterDemo()
        scene("S01", "01-host-list")
    }

    func testS02_DemoBuildSession() throws {
        guard !isPad else { throw XCTSkip("iPhone only") }
        enterDemo()
        openSession("build")
        scene("S02", "02-terminal-build")
    }

    func testS03_DemoDesktop() throws {
        guard !isPad else { throw XCTSkip("iPhone only") }
        enterDemo()
        openDesktop()
        scene("S03", "03-desktop")
    }

    func testS04_DemoShellSession() throws {
        guard !isPad else { throw XCTSkip("iPhone only") }
        enterDemo()
        openSession("shell")
        typeInTerminal("help\n")
        sleep(1)
        scene("S04", "04-terminal-shell")
    }

    // MARK: iPad (landscape, sidebar beside the detail)

    func testS11_PadSidebarSession() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        enterDemo()
        openSession("build")
        scene("S11", "11-sidebar-terminal")
    }

    func testS12_PadSidebarDesktop() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        enterDemo()
        openDesktop()
        scene("S12", "12-sidebar-desktop")
    }

    func testS13_PadSecondSession() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        enterDemo()
        openSession("server")
        scene("S13", "13-sidebar-server")
    }
}
