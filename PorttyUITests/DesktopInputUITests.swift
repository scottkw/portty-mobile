import XCTest

/// Plans 04-09 to 04-12: desktop pointer and key rows, iPad. They run against the app's fake desktop Mac
/// (`-uitest-scripted`, a .example name that answers the hello with the control right and never streams) with DEBUG dry
/// input on (`-uitest-dry-input`): the page keeps every frame back from the Mac, stands in for the picture a fake Mac
/// never sends, and reports a name-free summary of each frame on `desktop.inputProbe`.
/// `UI_NO_MAC=1 scripts/ui-sim.sh ipad -only-testing:PorttyUITests/DesktopInputUITests`.
///
/// SAFETY (run rule 3): no row runs against the developer's Mac, and every row checks `desktop.inputProbe` exists (dry
/// input is on) before it touches the stage.
final class DesktopInputUITests: PorttyUITestCase {
    private static let mac = "imac-in-the-kitchen-with-a-long-name-for-text-checks"

    private var status: XCUIElement { app.staticTexts["desktop.status"].firstMatch }
    private var probe: XCUIElement { element("desktop.inputProbe") }
    private var stage: XCUIElement { element("desktop.stage") }

    /// The probe's summaries so far.
    private var frames: [String] {
        (probe.value as? String ?? "").split(separator: " ").map(String.init)
    }

    /// A stage point clear of the centred Connecting card.
    private func point(_ dx: CGFloat, _ dy: CGFloat) -> XCUICoordinate {
        stage.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: dy))
    }

    /// Reset launch with dry input, add the fake desktop Mac, open its Desktop row, and check dry input and Control.
    /// False (with a report line) if anything is missing, before the stage is touched.
    private func openDryDesktop(_ row: String) -> Bool {
        guard isPad else {
            report(row, "skip", "iPad row")
            return false
        }
        launch(reset: true, extra: ["-uitest-scripted", "-uitest-dry-input"])
        addTypedMac("\(Self.mac).example")
        let desktopRow = app.buttons["Desktop, \(Self.mac)"].firstMatch
        guard desktopRow.waitForExistence(timeout: 20) else { return fail(row, "no Desktop row for the fake Mac") }
        desktopRow.tap()
        guard status.waitForExistence(timeout: 10) else { return fail(row, "the desktop did not open") }
        guard probe.waitForExistence(timeout: 10) else { return fail(row, "dry input is off") }
        guard !status.label.hasSuffix("View Only") else { return fail(row, "not in Control: \(status.label)") }
        guard stage.waitForExistence(timeout: 5) else { return fail(row, "no stage") }
        return true
    }

    private func fail(_ row: String, _ detail: String) -> Bool {
        report(row, "fail", detail)
        XCTFail(detail)
        return false
    }

    /// Waits until the probe holds every summary in `want` (after `since` frames), up to `seconds`.
    private func waitForFrames(_ want: [String], since: Int = 0, seconds: TimeInterval = 5) -> [String] {
        let deadline = Date().addingTimeInterval(seconds)
        var got: [String] = []
        while Date() < deadline {
            got = Array(frames.dropFirst(since))
            if want.allSatisfy(got.contains) { break }
            usleep(200_000)
        }
        return got
    }

    /// The touch path's frames (rmove from the trackpad adapter) mean XCUITest delivered touches, not mouse events.
    private func viaTouch(_ got: [String]) -> Bool { got.contains("rmove") }

    private func judge(_ row: String, _ ok: Bool, _ got: [String], _ what: String) {
        let detail: String
        if ok {
            detail = "\(what); probe: \(got.suffix(12).joined(separator: " "))"
        } else if viaTouch(got) {
            detail = "XCUITest delivered touches, not mouse events (dry input dropped them); move \(what) to the device list"
        } else {
            detail = "\(what) not seen; probe: \(got.suffix(12).joined(separator: " "))"
        }
        report(row, ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    // MARK: P1 hover

    /// XCUITest's hover() gives the page no pointer event in the Simulator (probe run 2026-12-04), while its scroll
    /// gesture does give one located mouse pointermove (no wheel). So the row tries hover first and, if nothing comes,
    /// uses that pointermove as the hover: either way a pointerType mouse move with no button reaches the page's mouse
    /// encoder and the probe. Real hover stays a device row (plan 04-13).
    func testP1_HoverReachesMousePath() {
        guard openDryDesktop("P1") else { return }
        var before = frames.count
        point(0.2, 0.8).hover()
        point(0.3, 0.75).hover()
        var got = waitForFrames(["move"], since: before, seconds: 3)
        var how = "hover() reached the mouse path as move"
        if !got.contains("move") {
            before = frames.count
            point(0.3, 0.75).scroll(byDeltaX: 0, deltaY: -120)
            got = waitForFrames(["move"], since: before)
            how = "hover() gave no pointer event in the Simulator (device row); the scroll gesture's mouse pointermove reached the mouse path as move"
        }
        judge("P1", got.contains("move") && !viaTouch(got), got, how)
    }
}
