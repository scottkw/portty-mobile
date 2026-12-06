import XCTest

/// Plan 05-13: the guest desktop against this Mac's real Share Desktop, started and driven by
/// scripts/guest-ui-sim.sh through Portty's local share API (the Simulator uses this Mac's tailnet identity, so the
/// Mac sees its own node knock). Only that script sets PORTTY_UI_GUEST_LIVE; every other run skips these rows.
///
/// RULE: no test taps, drags, swipes, pinches or types on "desktop.stage" or the web view; the Mac is the
/// developer's own. Waits on the stage sit on their own lines. Rows run in name order: GL2-GL4 continue GL1's
/// connection; GL5-GL8 each start from a reset launch and a fresh share. No row prints the Mac's name or the link.
final class GuestLiveUITests: PorttyUITestCase {
    private var macName: String { env("PORTTY_UI_MACNAME") }
    private var status: XCUIElement { element("desktop.status") }
    private var stage: XCUIElement { element("desktop.stage") }

    override func setUpWithError() throws {
        try XCTSkipUnless(env("PORTTY_UI_GUEST_LIVE") == "1", "live guest rows run only from scripts/guest-ui-sim.sh")
        XCTAssertFalse(macName.isEmpty, "no Mac name")
    }

    /// A host-side request, tagged with the row so a refusal names it.
    @discardableResult
    private func host(_ row: String, _ command: String) -> String {
        mac("\(row) \(command)", timeout: 60)
    }

    /// Types the link into the guest sheet and connects (GuestSessionUITests' flow, with a live link).
    private func connect(_ link: String) {
        XCTAssertTrue(link.hasPrefix("https://"), "no link from the harness")
        openGuestLinkSheet()
        let field = element("guest.field")
        tapWhenReady(field)
        field.typeText(link)
        tapWhenReady(app.buttons["Check Link"])
        tapWhenReady(app.buttons["Connect"])
    }

    private func statusContains(_ texts: [String], timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if status.exists, texts.allSatisfy({ status.label.contains($0) }) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        } while Date() < deadline
        return false
    }

    private var waitingCard: XCUIElement { element(labelContains: "Waiting for approval at \(macName)") }

    private func title(_ text: String, timeout: TimeInterval = 20) -> Bool {
        app.staticTexts[text].firstMatch.waitForExistence(timeout: timeout)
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

    /// Close on a final state, then back at the Macs list once the stage is gone.
    private func closeFinal() -> Bool {
        tapWhenReady(app.buttons["Close"].firstMatch)
        let gone = waitForNonExistence(stage, timeout: 10)
        return gone && app.navigationBars["Macs"].waitForExistence(timeout: 5)
    }

    private func finish(_ row: String, _ ok: Bool, _ detail: String) {
        report(row, ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func testGL1_AdmitGoesLiveViewOnly() {
        launch(reset: true)
        connect(host("GL1", "link"))
        let waiting = waitingCard.waitForExistence(timeout: 15)
        let admitted = host("GL1", "admit") == "ok"
        let live = statusContains(["Guest · Live", "View Only"], timeout: 30)
        shot("guest-live-GL1")
        let detail = "Waiting card \(waiting ? "shown" : "missing"), harness admit \(admitted ? "ok" : "failed"), "
            + (live ? "status Guest · Live · View Only" : (admitted ? "admitted, no picture" : "not admitted"))
        finish("GL1", waiting && admitted && live, detail)
    }

    func testGL2_GrantsFollowHost() {
        activate()
        let granted = host("GL2", "grant control clipboard") == "ok"
        let toast = element(labelContains: "You can now click and type on this Mac").waitForExistence(timeout: 15)
        let padClipboard = app.buttons["desktop.clipboard"].firstMatch.exists
        openOptions()
        let control = button(beginsWith: "Control").exists
        let clipboard = padClipboard || button(beginsWith: "Clipboard...").exists
        let padSendKeys = app.buttons["desktop.sendKeys"].firstMatch
        if padSendKeys.exists {
            closeOptions()
            tapWhenReady(padSendKeys)
        } else {
            tapWhenReady(button(beginsWith: "Send Keys"))
        }
        let sendKeys = button(beginsWith: "Mission Control").waitForExistence(timeout: 5)
        let noLock = !button(beginsWith: "Lock Screen").exists
        // Close the menu without choosing an item (never send keys to this Mac): tap the status line in the top bar.
        status.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        _ = waitForNonExistence(button(beginsWith: "Mission Control"), timeout: 3)
        let noUnlock = !app.buttons["desktop.unlock"].firstMatch.exists

        let removed = host("GL2", "grant none none") == "ok"
        let offToast = element(labelContains: "Control was turned off").waitForExistence(timeout: 15)
        let barGone = !app.buttons["desktop.clipboard"].firstMatch.exists && !app.buttons["desktop.sendKeys"].firstMatch.exists
        openOptions()
        let menuGone = !button(beginsWith: "Control").exists && !button(beginsWith: "Clipboard...").exists
            && !button(beginsWith: "Send Keys").exists
        closeOptions()
        let ok = granted && toast && control && clipboard && sendKeys && noLock && noUnlock && removed && offToast && barGone && menuGone
        let detail = "grant \(toast ? "toast shown" : "toast missing"), Control \(control ? "offered" : "missing"), "
            + "Clipboard \(clipboard ? "shown" : "missing"), Send Keys \(sendKeys ? "open" : "missing"), "
            + "Lock Screen \(noLock ? "absent" : "offered"), Unlock \(noUnlock ? "absent" : "shown"); "
            + "removal \(offToast ? "toast shown" : "toast missing"), controls \(barGone && menuGone ? "hidden" : "still shown")"
            + (granted && removed ? "" : ", harness grant failed")
        finish("GL2", ok, detail)
    }

    func testGL3_RevokeDisconnects() {
        activate()
        let revoked = host("GL3", "revoke") == "ok"
        let shown = title("You were disconnected")
        let closeOnly = app.buttons["Close"].firstMatch.exists && !app.buttons["Try Again"].firstMatch.exists
            && !app.buttons["Reconnect"].firstMatch.exists && !app.buttons["Ask Again"].firstMatch.exists
        let detail = "harness revoke \(revoked ? "ok" : "failed"), "
            + "\(shown ? "'You were disconnected'" : "title missing") with \(closeOnly ? "Close only" : "other buttons")"
        finish("GL3", revoked && shown && closeOnly, detail)
    }

    /// A revoked device is on the share's deny-list: reopening the saved link reads as denied (RESEARCH Q4).
    func testGL4_ReconnectAfterRevokeIsDenied() {
        activate()
        let closed = closeFinal()
        let row = app.buttons["\(macName), guest link, opened today"].firstMatch
        let list = app.collectionViews.firstMatch
        for _ in 0..<5 where !(row.exists && app.windows.firstMatch.frame.contains(CGPoint(x: row.frame.midX, y: row.frame.midY))) {
            list.swipeUp()
        }
        tapWhenReady(row)
        let denied = title("\(macName) didn't let you in")
        let back = denied && closeFinal()
        let detail = "Close \(closed ? "returns to the list" : "failed"), reopening the saved link "
            + "\(denied ? "shows didn't let you in" : "showed no denial"), Close \(back ? "returns" : "failed")"
        finish("GL4", closed && denied && back, detail)
    }

    func testGL5_ShareEnded() {
        launch(reset: true)
        connect(host("GL5", "restart"))
        let waiting = waitingCard.waitForExistence(timeout: 15)
        let admitted = host("GL5", "admit") == "ok"
        let opened = statusContains(["Guest ·"], timeout: 15)
        let stopped = host("GL5", "stop") == "ok"
        let shown = title("Sharing has ended") && app.buttons["Delete Link"].firstMatch.exists
        tapWhenReady(app.buttons["Delete Link"].firstMatch)
        let gone = waitForNonExistence(stage, timeout: 10)
        let rowGone = gone && waitForNonExistence(app.staticTexts["Shared with You"].firstMatch, timeout: 5)
        let ok = waiting && admitted && opened && stopped && shown && rowGone
        let detail = "admitted \(waiting && admitted && opened ? "ok" : "failed"), harness stop \(stopped ? "ok" : "failed"), "
            + "\(shown ? "'Sharing has ended' with Delete Link" : "title or Delete Link missing"), "
            + "Delete Link \(rowGone ? "returns and empties Shared with You" : "left the desktop or the row")"
        finish("GL5", ok, detail)
    }

    func testGL6_OldLinkInvalid() {
        launch(reset: true)
        let old = host("GL6", "restart")
        let fresh = host("GL6", "restart")
        connect(old)
        let shown = title("This link no longer works") && app.buttons["Delete Link"].firstMatch.exists
        let back = shown && closeFinal()
        let detail = "two shares \(fresh.hasPrefix("https://") && fresh != old ? "started" : "not started"), "
            + "old link \(shown ? "shows 'This link no longer works' with Delete Link" : "showed no link-invalid state")"
            + ", Close \(back ? "returns" : "failed")"
        finish("GL6", fresh.hasPrefix("https://") && fresh != old && shown && back, detail)
    }

    func testGL7_Denied() {
        launch(reset: true)
        connect(host("GL7", "restart"))
        let waiting = waitingCard.waitForExistence(timeout: 15)
        let denied = host("GL7", "deny") == "ok"
        let shown = title("\(macName) didn't let you in")
        let back = shown && closeFinal()
        let detail = "Waiting card \(waiting ? "shown" : "missing"), harness deny \(denied ? "ok" : "failed"), "
            + "\(shown ? "shows didn't let you in" : "no denial shown"), Close \(back ? "returns" : "failed")"
        finish("GL7", waiting && denied && shown && back, detail)
    }

    /// The same link opened in Mobile Safari on this Simulator is a newer connection from the same node; the Mac
    /// cuts the app's socket with 4434. Safari comes to the front, so the app's background ending may land first:
    /// the row reports which ending it saw.
    func testGL8_ReplacedBySafari() {
        launch(reset: true)
        connect(host("GL8", "restart"))
        let waiting = waitingCard.waitForExistence(timeout: 15)
        let admitted = host("GL8", "admit") == "ok"
        let live = statusContains(["Guest · Live"], timeout: 30)
        let opened = host("GL8", "safari-open") == "ok"
        RunLoop.current.run(until: Date().addingTimeInterval(8))  // Safari loads the page and knocks
        app.activate()
        let replaced = title("Opened elsewhere on this device") && app.buttons["Watch Here"].firstMatch.exists
        let background = !replaced && app.staticTexts["Disconnected while Portty was in the background"].firstMatch.exists
        let back = (replaced || background) && closeFinal()
        let detail = "live \(waiting && admitted && live ? "ok" : "failed"), Safari \(opened ? "opened the link" : "failed"), "
            + (replaced ? "app shows 'Opened elsewhere on this device' with Watch Here"
                : background ? "app shows the background ending (Safari in front ended it first)" : "no ending shown")
            + ", Close \(back ? "returns" : "failed")"
        finish("GL8", waiting && admitted && live && opened && replaced && back, detail)
    }

    /// Optional (UI_SLOW=1): the Mac's own 5-minute admit timeout.
    func testGL9_AdmitTimeout() throws {
        guard env("PORTTY_UI_SLOW") == "1" else {
            report("GL9", "skip", "UI_SLOW not set")
            throw XCTSkip("UI_SLOW not set")
        }
        launch(reset: true)
        connect(host("GL9", "restart"))
        let waiting = waitingCard.waitForExistence(timeout: 15)
        let shown = title("No answer from \(macName)", timeout: 310)
        let back = shown && closeFinal()
        finish("GL9", waiting && shown && back, "Waiting card \(waiting ? "shown" : "missing"), "
            + "\(shown ? "'No answer from' after the Mac's timeout" : "no timeout shown"), Close \(back ? "returns" : "failed")")
    }
}
