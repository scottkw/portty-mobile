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
}
