import UIKit
import XCTest

/// Plan 07-03 (STORE-05): the App Store screenshots, captured in Demo Mode only (no Mac, no tailnet, no network).
/// Run through scripts/store-shots.sh, which sets PORTTY_UI_SHOTS (a staging folder) and PORTTY_BANNED (the product
/// names that must never appear on screen). Each scene starts from a clean launch (`-uitest-reset`, so the app lock is
/// off) and enters Demo Mode through the real Try Demo Mode button. No scene opens Settings.
@MainActor
final class StoreScreenshotUITests: DuoUITestCase {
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
        // The iPad and the Duo raise their software keyboard for a writable session and it would cover half the shot; the phone
        // keeps only the key bar, which is a feature worth showing.
        if isPad || isDuo, app.buttons["Hide Keyboard"].exists {
            app.buttons["Hide Keyboard"].firstMatch.tap()
            sleep(1)
        }
    }

    private func openDesktop() {
        tapWhenReady(app.buttons["Desktop, demo-studio"].firstMatch, timeout: 20)
        let status = element("desktop.status")
        let deadline = Date().addingTimeInterval(45)  // the first web view of a run can take a while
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
        // The raw capture of a landscape screen is a portrait pixel buffer plus an EXIF orientation tag; viewers that
        // ignore the tag would show it sideways. Draw it upright (opaque, so no alpha either) before saving.
        let shot = XCUIScreen.main.screenshot().image
        let format = UIGraphicsImageRendererFormat()
        format.scale = shot.scale
        format.opaque = true
        let data = UIGraphicsImageRenderer(size: shot.size, format: format).pngData { _ in
            shot.draw(in: CGRect(origin: .zero, size: shot.size))
        }
        XCTAssertNoThrow(try data.write(to: URL(fileURLWithPath: dir).appending(path: "\(name).png")))
    }

    private func scene(_ row: String, _ name: String) {
        capture(name)
        report(row, "pass", name)
    }

    // MARK: iPhone (portrait)

    func testS01_DemoHostList() throws {
        guard !isPad, !isDuo else { throw XCTSkip("iPhone only") }
        enterDemo()
        scene("S01", "01-host-list")
    }

    func testS02_DemoBuildSession() throws {
        guard !isPad, !isDuo else { throw XCTSkip("iPhone only") }
        enterDemo()
        openSession("build")
        scene("S02", "02-terminal-build")
    }

    func testS03_DemoDesktop() throws {
        guard !isPad, !isDuo else { throw XCTSkip("iPhone only") }
        enterDemo()
        openDesktop()
        scene("S03", "03-desktop")
    }

    /// The server session: short lines that fit the phone's width (the shell's opening line is wider than 80 columns
    /// of a phone screen and would show clipped).
    func testS04_DemoServerSession() throws {
        guard !isPad, !isDuo else { throw XCTSkip("iPhone only") }
        enterDemo()
        openSession("server")
        sleep(4)  // a few live lines after the opening log
        scene("S04", "04-terminal-server")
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

    // MARK: iPhone Duo (Simulator only; run through `UI_NO_MAC=1 UI_POSE_SECS=180 scripts/ui-sim.sh duo`, then
    // `scripts/store-shots.sh duo-import`). Standard (closed, outer display) and flat-open (inner display) layouts
    // only, never laptop mode. XCUITest cannot move the hinge: a scene that needs a pose asks for it through
    // requirePose, which writes a POSE-REQUEST line for whoever sets the pose in the Simulator.

    /// The window is the whole display: about 466 pt wide on the outer display, 669 or 951 pt on the inner one.
    private func duoPose(_ name: String, inner: Bool) throws {
        try requirePose(name) { inner ? $0.window.width >= 600 : $0.window.width < 500 }
        sleep(2)  // the layout settles after a posture change
    }

    func testS21_DuoOuterTerminal() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        enterDemo()
        try duoPose("closed", inner: false)
        openSession("build")
        scene("S21", "store-shots-duo-outer-21-terminal")
    }

    func testS22_DuoInnerSplit() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        enterDemo()
        try duoPose("open-turned", inner: true)
        openSession("build")
        scene("S22", "store-shots-duo-inner-22-split")
    }

    func testS23_DuoInnerDesktop() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        enterDemo()
        try duoPose("open-turned", inner: true)
        openDesktop()
        scene("S23", "store-shots-duo-inner-23-desktop")
    }
}
