import XCTest

/// Plan 04-10 (IPAD-07): rotating the iPad with a desktop open keeps the picture fitted, silently: no zoom HUD, no
/// status change and nothing toward the Mac. It runs against the app's fake desktop Mac (`-uitest-scripted`) with DEBUG
/// dry input on (`-uitest-dry-input`), as DesktopInputUITests does (its open helper is copied here). The fake Mac never
/// streams, so the status stays on its connecting line; the fit geometry itself is covered by the page's fit.test.ts.
/// `UI_NO_MAC=1 scripts/ui-sim.sh ipad -only-testing:PorttyUITests/DesktopFitUITests`.
///
/// SAFETY (run rule 3): no row runs against the developer's Mac, the row checks `desktop.inputProbe` exists (dry input is
/// on) before anything else, and the stage is never touched: only the Simulator rotates.
final class DesktopFitUITests: PorttyUITestCase {
    private static let mac = "imac-in-the-kitchen-with-a-long-name-for-text-checks"

    private var status: XCUIElement { app.staticTexts["desktop.status"].firstMatch }
    private var probe: XCUIElement { element("desktop.inputProbe") }
    /// How many zoom events (each one shows the zoom HUD) the page has posted: a DEBUG element, as the HUD lives 1 s.
    private var zoomEvents: Int { Int(element("desktop.zoomEvents").value as? String ?? "") ?? -1 }
    private var probeValue: String { probe.value as? String ?? "" }

    /// Reset launch with dry input, add the fake desktop Mac, open its Desktop row, and check dry input is on.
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
        return true
    }

    private func fail(_ row: String, _ detail: String) -> Bool {
        report(row, "fail", detail)
        XCTFail(detail)
        return false
    }

    // MARK: P4 rotation keeps the fit

    /// Landscape and back: no zoom event (so no HUD), no status change, no probe frame. As a control, Fit to Screen (a
    /// local zoom command, nothing toward the Mac) must then count one zoom event, proving the counter is live.
    func testP4_RotationKeepsFit() {
        guard openDryDesktop("P4") else { return }
        defer { XCUIDevice.shared.orientation = .portrait }
        sleep(2)
        let statusBefore = status.label
        let probeBefore = probeValue
        let zoomsBefore = zoomEvents
        var statusSeen: Set<String> = [statusBefore]
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            let until = Date().addingTimeInterval(3)
            while Date() < until {
                statusSeen.insert(status.label)
                usleep(250_000)
            }
        }
        let zoomsAfter = zoomEvents
        let probeAfter = probeValue
        let silent = probeAfter == probeBefore

        tapWhenReady(app.buttons["desktop.options"].firstMatch)
        tapWhenReady(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Fit to Screen")).firstMatch)
        var control = zoomEvents
        let deadline = Date().addingTimeInterval(3)
        while control != zoomsAfter + 1, Date() < deadline {
            usleep(200_000)
            control = zoomEvents
        }
        let counterLive = zoomsBefore >= 0 && control == zoomsAfter + 1

        let ok = zoomsAfter == zoomsBefore && statusSeen.count == 1 && silent && counterLive
        let detail = "rotate landscape and back: zoom events \(zoomsAfter - zoomsBefore) (HUD \(zoomsAfter == zoomsBefore ? "none" : "shown")), status \(statusSeen.count == 1 ? "unchanged" : "changed (\(statusSeen.count) values)"), probe \(silent ? "gained no frame" : "gained frames: \(probeAfter)"); control Fit to Screen \(counterLive ? "counted one zoom event" : "counted \(control - zoomsAfter)")"
        report("P4", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }
}
