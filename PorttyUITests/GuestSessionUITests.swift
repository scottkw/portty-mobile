import XCTest

/// Plan 05-09: the guest desktop's states against a scripted share server (`-uitest-guest`), never a real Mac. The
/// scripted server sends no WebRTC answer, so these rows never reach a picture (GuestChromeTests covers Live).
/// `UI_NO_MAC=1 UI_SIGN=adhoc scripts/ui-sim.sh both -only-testing:PorttyUITests/GuestSessionUITests`.
final class GuestSessionUITests: PorttyUITestCase {
    /// The approved non-routable example name; test targets only.
    private static let link = "https://my-mac.tailnet.ts.net:7444/desktop/guest/?cap=uitest-token-1"

    private var status: XCUIElement { element("desktop.status") }
    private var stage: XCUIElement { element("desktop.stage") }

    /// Launches with the scenario tokens and opens the test link (GuestLinkUITests' connect flow).
    private func connect(_ scenario: String) {
        launch(reset: true, extra: ["-uitest-fixture", "firstrun-online", "-uitest-guest", scenario])
        openGuestLinkSheet()
        let field = element("guest.field")
        tapWhenReady(field)
        field.typeText(Self.link)
        tapWhenReady(app.buttons["Check Link"])
        tapWhenReady(app.buttons["Connect"])
    }

    private func statusContains(_ text: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if status.exists, status.label.contains(text) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < deadline
        return false
    }

    /// Back at the Macs list: the stage is gone and, on iPhone, the Macs bar is back; on iPad the placeholder shows.
    private func backAtList() -> Bool {
        let gone = waitForNonExistence(stage, timeout: 5)
        return gone && (isPad ? element("workspace.placeholder").waitForExistence(timeout: 5)
            : app.navigationBars["Macs"].waitForExistence(timeout: 5))
    }

    func testGS1_WaitingThenCancel() {
        connect("waiting")
        let card = app.staticTexts["Waiting for approval at my-mac"].waitForExistence(timeout: 10)
            || element(labelContains: "Waiting for approval at my-mac").waitForExistence(timeout: 1)
        let line = statusContains("Guest · Waiting for approval", timeout: 10)
        tapWhenReady(app.buttons["Cancel"])
        let back = backAtList()
        let ok = card && line && back
        let detail = "Waiting card \(card ? "shown" : "missing"), status \(line ? "Guest · Waiting for approval" : "'\(status.label)'"), "
            + "Cancel \(back ? "returns to the list" : "left the desktop")"
        report("GS1", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    private func button(beginsWith label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
    }

    private func openOptions() {
        tapWhenReady(app.buttons["desktop.options"].firstMatch)
        _ = button(beginsWith: "Fit to Screen").waitForExistence(timeout: 5)
    }

    /// Fit to Screen is local: choosing it only closes the menu.
    private func closeOptions() {
        let fit = button(beginsWith: "Fit to Screen")
        if fit.exists { fit.tap() }
        _ = waitForNonExistence(fit, timeout: 3)
    }

    /// The scripted server admits view-only, then grants control and clipboard on the same connection.
    func testGS2_GrantsShowControls() {
        connect("admitGrant")
        let toast = element(labelContains: "You can now click and type on this Mac").waitForExistence(timeout: 15)
        let line = statusContains("Guest ·", timeout: 5)
        // The iPad's own items when its toolbar is wide enough, otherwise inside Desktop Options.
        let padClipboard = app.buttons["desktop.clipboard"].firstMatch.exists
        let noPadShow = !app.buttons["desktop.show"].firstMatch.exists
        openOptions()
        let control = button(beginsWith: "Control").exists
        let clipboard = padClipboard || button(beginsWith: "Clipboard...").exists
        let noShow = noPadShow && !button(beginsWith: "Show...").exists
        let padSendKeys = app.buttons["desktop.sendKeys"].firstMatch
        if padSendKeys.exists {
            closeOptions()
            tapWhenReady(padSendKeys)
        } else {
            tapWhenReady(button(beginsWith: "Send Keys"))
        }
        let sendKeys = button(beginsWith: "Mission Control").waitForExistence(timeout: 5)
        let noLock = !button(beginsWith: "Lock Screen").exists
        let ok = toast && line && control && clipboard && noShow && sendKeys && noLock
        let detail = "grant toast \(toast ? "shown" : "missing"), status \(line ? "Guest" : "'\(status.label)'"), "
            + "Control \(control ? "offered" : "missing"), Clipboard \(clipboard ? "shown" : "missing"), "
            + "Show \(noShow ? "hidden" : "shown"), Send Keys \(sendKeys ? "open" : "missing"), "
            + "Lock Screen \(noLock ? "absent" : "offered")"
        report("GS2", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// Admitted view-only and left so: nothing that drives the Mac, no clipboard, no picker.
    func testGS3_ViewOnlyHidesControls() {
        connect("admittedViewOnly")
        let opened = stage.waitForExistence(timeout: 10) && statusContains("Guest ·", timeout: 5)
        // The admission and rights land within a second; no control may appear after them either.
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        let noBar = !app.buttons["desktop.keyboard"].firstMatch.exists && !app.buttons["desktop.sendKeys"].firstMatch.exists
            && !app.buttons["desktop.clipboard"].firstMatch.exists && !app.buttons["desktop.show"].firstMatch.exists
        openOptions()
        let menu = button(beginsWith: "Fit to Screen").exists
        let noMenu = !button(beginsWith: "Send Keys").exists && !button(beginsWith: "Clipboard...").exists
            && !button(beginsWith: "Control").exists && !button(beginsWith: "Show...").exists
            && !button(beginsWith: "Trackpad").exists
        closeOptions()
        let ok = opened && noBar && menu && noMenu
        let detail = "desktop \(opened ? "open" : "missing"), toolbar \(noBar ? "has no keyboard, Send Keys, Clipboard or Show" : "shows a control"), "
            + "Desktop Options \(menu ? (noMenu ? "has no Mode, Touch, Send Keys, Clipboard or Show" : "lists a control") : "did not open")"
        report("GS3", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }
}
