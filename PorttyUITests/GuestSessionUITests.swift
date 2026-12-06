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

    /// Each scenario's final state: its UI-SPEC title and buttons, primary first (GUEST-03).
    private static let endings: [(scenario: String, title: String, buttons: [String])] = [
        ("deny", "my-mac didn't let you in", ["Close"]),
        ("admitTimeout", "No answer from my-mac", ["Ask Again", "Close"]),
        ("revoke", "You were disconnected", ["Close"]),
        ("shareEnded", "Sharing has ended", ["Delete Link", "Close"]),
        ("tokenInvalidClose", "This link no longer works", ["Delete Link", "Close"]),
        ("fail403", "This device can't open this link", ["Close"]),
        ("replaced", "Opened elsewhere on this device", ["Watch Here", "Close"]),
        ("full", "Too many viewers", ["Try Again", "Close"]),
        ("waitingThenDrop", "Connection lost while waiting", ["Ask Again", "Close"]),
        // Get Tailscale shows too when the Simulator's Mac has no tailnet address.
        ("unreachable", "Can't reach my-mac", ["Try Again", "Close"]),
    ]

    func testGS4_Endings() {
        executionTimeAllowance = 600  // ten relaunches at 26-40 s each: about 320 s on iPad, over the 300 s default
        var failed: [String] = []
        for ending in Self.endings {
            connect(ending.scenario)
            let title = app.staticTexts[ending.title].firstMatch.waitForExistence(timeout: 15)
            let buttons = ending.buttons.filter { !app.buttons[$0].firstMatch.exists }
            var extra = ""
            if ending.scenario == "full" {
                // Try Again is held for 2 s after the close (UI-SPEC U-15), then usable.
                let tryAgain = app.buttons["Try Again"].firstMatch
                let held = tryAgain.exists && !tryAgain.isEnabled
                let released = NSPredicate(format: "isEnabled == true")
                let enabled = XCTWaiter.wait(for: [expectation(for: released, evaluatedWith: tryAgain)], timeout: 5) == .completed
                extra = ", Try Again \(held ? "held" : "not held") then \(enabled ? "enabled" : "still disabled")"
                if !(held && enabled) { extra += " (fail)" }
            }
            if ending.scenario == "shareEnded" {
                tapWhenReady(app.buttons["Delete Link"].firstMatch)
                let back = backAtList()
                extra = ", Delete Link \(back ? "returns to the list" : "left the desktop")"
                if !back { extra += " (fail)" }
            }
            let ok = title && buttons.isEmpty && !extra.contains("(fail)")
            let detail = "\(title ? "'\(ending.title)'" : "title missing") with "
                + "\(buttons.isEmpty ? ending.buttons.joined(separator: ", ") : "missing \(buttons.joined(separator: ", "))")\(extra)"
            report("GS4-\(ending.scenario)", ok ? "pass" : "fail", detail)
            if !ok { failed.append("\(ending.scenario): \(detail)") }
            app.terminate()
        }
        XCTAssertTrue(failed.isEmpty, failed.joined(separator: "; "))
    }

    /// Background ends a guest; back on screen it says why, and Reconnect starts one new connection.
    func testGS5_BackgroundReconnect() {
        connect("readmit")
        let opened = stage.waitForExistence(timeout: 10) && statusContains("Guest ·", timeout: 5)
        // The re-admission lands within a second of the open.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCUIDevice.shared.press(.home)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        app.activate()
        let title = app.staticTexts["Disconnected while Portty was in the background"].firstMatch
        let ended = title.waitForExistence(timeout: 10) && app.buttons["Reconnect"].firstMatch.exists
        if ended { app.buttons["Reconnect"].firstMatch.tap() }
        let resumed = ended && waitForNonExistence(title, timeout: 10) && !statusContains("Disconnected", timeout: 1)
        let ok = opened && ended && resumed
        let detail = "desktop \(opened ? "open" : "missing"), after background \(ended ? "shows the background ending with Reconnect" : "no ending shown"), "
            + "Reconnect \(resumed ? "leaves the final state" : "did not reconnect")"
        report("GS5", ok ? "pass" : "fail", detail)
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
