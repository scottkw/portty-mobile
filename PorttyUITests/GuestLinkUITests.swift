import XCTest

/// Plan 05-07: opening someone else's Share Desktop link from the + menu. The guest Mac is a scripted share server
/// (`-uitest-guest`), never a real Mac. Saving needs the Keychain:
/// `UI_NO_MAC=1 UI_SIGN=adhoc scripts/ui-sim.sh both -only-testing:PorttyUITests/GuestLinkUITests`.
final class GuestLinkUITests: PorttyUITestCase {
    /// The approved non-routable example name; test targets only.
    private static let host = "my-mac.tailnet.ts.net"
    private static let link = "https://\(host):7444/desktop/guest/?cap=uitest-token-1"

    private var field: XCUIElement { element("guest.field") }

    private func launchGuest() {
        launch(reset: true, extra: ["-uitest-fixture", "firstrun-online", "-uitest-guest", "waiting"])
    }

    /// Empty or showing only its placeholder.
    private var fieldIsEmpty: Bool {
        guard field.exists else { return true }
        let value = field.value as? String ?? ""
        return value.isEmpty || value == "Type the link"
    }

    func testG1_TypeLinkConnects() {
        launchGuest()
        openGuestLinkSheet()
        tapWhenReady(field)
        field.typeText(Self.link)
        tapWhenReady(app.buttons["Check Link"])
        let confirmed = app.staticTexts["my-mac"].waitForExistence(timeout: 5)
            && app.staticTexts["Share Desktop link for \(Self.host)"].exists
        let cleared = fieldIsEmpty
        tapWhenReady(app.buttons["Connect"])
        let opened = element("desktop.stage").waitForExistence(timeout: 10) && element("desktop.status").exists
            && app.staticTexts["my-mac"].exists
        var back = true
        if !isPad {
            backToMacs()
            back = app.navigationBars["Macs"].waitForExistence(timeout: 5)
                && waitForNonExistence(element("desktop.stage"), timeout: 5)
        }
        let ok = confirmed && cleared && opened && back
        let detail = "confirmation \(confirmed ? "shows Mac and host" : "missing"), field \(cleared ? "empty" : "kept text"), "
            + "desktop \(opened ? "opened" : "missing"), back \(back ? "returns to Macs" : "failed")"
        report("G1", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }
}
