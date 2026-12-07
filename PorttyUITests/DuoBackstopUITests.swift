import XCTest

/// Phase 6 plan 06-08 backstop (UI-SPEC UI Considerations): the iPhone Duo Settings footer and the laptop View Only
/// message at the largest accessibility text size, and titles on the Duo's vertical bars. Screenshots only (to
/// PORTTY_UI_SHOTS, under build/); Claude reviews them for clipped or truncated text. Demo hosts and fake Macs only:
/// `UI_NO_MAC=1 scripts/ui-sim.sh both|duo -only-testing:PorttyUITests/DuoBackstopUITests` (B3 needs UI_POSE_SECS).
final class DuoBackstopUITests: DuoUITestCase {
    private static let largest = "accessibility-extra-extra-extra-large"

    override func tearDown() {
        mac("contentsize default")
        super.tearDown()
    }

    /// B1 (iPhone, synthetic fold so a hinge is reported): Settings scrolled to the iPhone Duo section at the largest
    /// size. Demo Mode has no Settings (U-06), so this is a plain launch.
    func testB1_SettingsAtLargestSize() throws {
        guard !isPad, !isDuo else { throw XCTSkip("iPhone only") }
        XCTAssertEqual(mac("contentsize \(Self.largest)"), "ok")
        launch(reset: true, extra: ["-uitest-fold", "horizontal"])
        openSettings()
        // At this size the stepper row is not loaded, so revealToggle finds no list: drag inside the sheet instead (the
        // first drag raises it to the large detent, the rest scroll).
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        for _ in 0..<14 where !(toggle.exists && toggle.frame.maxY < app.windows.firstMatch.frame.maxY) {
            from.press(forDuration: 0.05, thenDragTo: to)
        }
        let shown = toggle.exists
        sleep(1)
        shot("duo-b1-settings-largest")
        report("B1", shown ? "pass" : "fail", "iPhone Duo section at the largest size: toggle shown \(shown); shot duo-b1-settings-largest-\(device)")
        XCTAssertTrue(shown)
    }

    /// B2 (iPad, synthetic fold, Demo desktop with dry input): View Only's laptop message at the largest size. View Only
    /// is chosen at the default size (the item can sit off screen in the long menu at the largest size).
    func testB2_ViewOnlyMessageAtLargestSize() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        var problems = enterLaptopDesktop()
        guard probe.exists else { return finishB2(problems) }
        openOptions()
        tapWhenReady(menuItem("View Only"))
        let message = element(labelContains: "View Only is on.")
        if !message.waitForExistence(timeout: 5) { problems.append("no View Only message") }
        XCTAssertEqual(mac("contentsize \(Self.largest)"), "ok")
        sleep(2)  // relayout at the new size
        if !message.exists { problems.append("message gone at the largest size") }
        shot("duo-b2-view-only-largest")
        finishB2(problems)
    }

    private func finishB2(_ problems: [String]) {
        report("B2", problems.isEmpty ? "pass" : "fail",
               (problems + ["shot duo-b2-view-only-largest-\(device)"]).joined(separator: "; "))
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "; "))
    }

    /// B3 (Duo, closed): the demo "build" session's title and subtitle on the outer display's vertical bars.
    func testB3_DuoVerticalBarTitles() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        launchDemo()
        let readout = try requirePose("closed") { $0.horizontal == "compact" && $0.division == "none" }
        tapRevealing(sessionRow("build"))
        let live = element(labelContains: "· Live").waitForExistence(timeout: 20)
        sleep(1)
        shot("duo-b3-vertical-bars")
        reportDuo("B3", live ? "pass" : "fail", "\(readout.raw) live=\(live); shot duo-b3-vertical-bars-\(device)")
        XCTAssertTrue(live, "build never Live")
    }
}
