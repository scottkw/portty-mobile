import XCTest

/// Plan 05-12 (GUEST-06): a build with the guest-link flag off has no guest entry point. Runs only in a flag-off build:
/// `UI_NO_MAC=1 UI_GUEST_LINKS=off scripts/ui-sim.sh both -only-testing:PorttyUITests/GuestFlagOffUITests`.
/// Every row skips in a flag-on run, so a full suite run never fails on it. Fixtures only; no Mac, no network.
final class GuestFlagOffUITests: PorttyUITestCase {
    /// The approved non-routable example name; test targets only.
    private static let link = "https://my-mac.tailnet.ts.net:7444/desktop/guest/?cap=uitest-token-3"
    /// The full checklist, so its guest footer link would show if it were compiled in.
    private static let fixture = ["-uitest-fixture", "firstrun-offline"]

    override func setUpWithError() throws {
        try super.setUpWithError()
        guard env("PORTTY_UI_GUEST_LINKS") == "off" else {
            throw XCTSkip("needs a flag-off build: UI_GUEST_LINKS=off scripts/ui-sim.sh")
        }
    }

    private func finish(_ row: String, _ ok: Bool, _ detail: String) {
        report(row, ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    private var guestItem: XCUIElement { app.buttons["Open a Guest Link"].firstMatch }

    func testGF1_PlainAddButton() {
        launch(reset: true, extra: Self.fixture)
        let bar = app.navigationBars["Macs"]
        let plain = bar.buttons["Add Mac"].waitForExistence(timeout: 10)
        let noMenu = !bar.buttons["Add"].exists
        let noItemBefore = !guestItem.exists
        bar.buttons["Add Mac"].tap()
        let sheet = app.navigationBars["Add Macs"].waitForExistence(timeout: 5)
        let noItemAfter = !guestItem.exists
        let ok = plain && noMenu && noItemBefore && sheet && noItemAfter
        finish("GF1", ok, "Add Mac button \(plain), no Add menu \(noMenu), tap opens Add Macs \(sheet), "
            + "no Open a Guest Link on the list \(noItemBefore) or in the sheet \(noItemAfter)")
    }

    func testGF2_NoGuestSurfaces() {
        launch(reset: true, extra: Self.fixture + ["-uitest-pending-link", Self.link])
        let loaded = app.staticTexts["Set up Portty"].waitForExistence(timeout: 10)
        var pending = false, shared = false, footer = false
        // Look on each screenful of the host list: list cells load lazily.
        for i in 0..<4 {
            if i > 0 { app.swipeUp() }
            pending = pending || element(labelContains: "Share Desktop link for").exists
                || element(labelContains: "Saved from the share sheet").exists
            shared = shared || element(labelContains: "Shared with You").exists
            footer = footer || guestItem.exists || element(labelContains: "Got a Share Desktop link from someone?").exists
        }
        tapWhenReady(app.navigationBars["Macs"].buttons["Settings"].firstMatch)
        let settings = app.navigationBars["Settings"].waitForExistence(timeout: 5)
        var section = false, deleteAll = false
        var reachedEnd = false
        for i in 0..<8 where !reachedEnd {
            if i > 0 { app.swipeUp() }
            section = section || app.staticTexts["Guest Links"].exists || element("settings.guestCount").exists
            deleteAll = deleteAll || app.buttons["Delete All Guest Links"].exists
            // Acknowledgements is the last row, after where Guest Links would sit, so the scan covered it.
            reachedEnd = app.buttons["Acknowledgements"].exists
        }
        let ok = loaded && !pending && !shared && !footer && settings && reachedEnd && !section && !deleteAll
        finish("GF2", ok, "checklist \(loaded); pending section \(pending ? "shown" : "absent"), "
            + "Shared with You \(shared ? "shown" : "absent"), checklist guest link \(footer ? "shown" : "absent"); "
            + "Settings scanned to the end \(reachedEnd), Guest Links section \(section ? "shown" : "absent"), "
            + "Delete All Guest Links \(deleteAll ? "shown" : "absent")")
    }
}
