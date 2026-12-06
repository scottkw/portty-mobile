import UIKit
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

    private func pasteText(_ text: String) {
        // The runner and the app share the Simulator's pasteboard; only the app's Paste control reads it.
        UIPasteboard.general.string = text
        tapWhenReady(app.buttons["Paste"])
    }

    private func errorShows(_ text: String) -> Bool {
        app.staticTexts[text].waitForExistence(timeout: 5)
    }

    /// Deletes what the focused field holds (the cursor stays at the end after typing and Check Link).
    private func clearField(_ count: Int) {
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: count))
    }

    func testG2_PasteValidLink() {
        launchGuest()
        openGuestLinkSheet()
        pasteText(Self.link)
        let confirmed = app.staticTexts["my-mac"].waitForExistence(timeout: 5)
            && app.staticTexts["Share Desktop link for \(Self.host)"].exists
        let hidden = fieldIsEmpty && !element(labelContains: "uitest-token").exists
        let ok = confirmed && hidden
        let detail = "Paste \(confirmed ? "shows the confirmation" : "showed no confirmation"), "
            + "pasted text \(hidden ? "never shown" : "shown")"
        report("G2", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func testG3_IntakeErrors() {
        launchGuest()
        openGuestLinkSheet()
        let check = app.buttons["Check Link"]
        let disabledEmpty = check.waitForExistence(timeout: 5) && !check.isEnabled
        pasteText("hello")
        let noLink = errorShows("Your clipboard doesn't have a link. Copy the Share Desktop link, then tap Paste.")
        let wrongShape = "This isn't a Portty Share Desktop link. Ask the person at the Mac to copy it again from Share Desktop."
        let http = "http://\(Self.host):7444/desktop/guest/?cap=x"
        tapWhenReady(field)
        field.typeText(http)
        tapWhenReady(check)
        let httpRefused = errorShows(wrongShape) && !app.buttons["Connect"].exists
        clearField(http.count)
        let noPort = "https://\(Self.host)/desktop/guest/?cap=x"
        app.typeText(noPort)
        tapWhenReady(check)
        let noPortRefused = errorShows(wrongShape) && !app.buttons["Connect"].exists
        clearField(noPort.count)
        let disabledCleared = fieldIsEmpty && !check.isEnabled
        let ok = disabledEmpty && noLink && httpRefused && noPortRefused && disabledCleared
        let detail = "Check Link \(disabledEmpty ? "disabled" : "enabled") when empty, no-link error \(noLink ? "shown" : "missing"), "
            + "http \(httpRefused ? "refused" : "accepted"), no port \(noPortRefused ? "refused" : "accepted"), "
            + "after clearing \(disabledCleared ? "disabled" : "enabled")"
        report("G3", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func testG4_EntryPoints() {
        launch(reset: true, extra: ["-uitest-fixture", "firstrun-online"])
        let footer = app.buttons["Open a Guest Link"]
        let list = app.collectionViews.firstMatch
        for _ in 0..<4 where !(footer.exists && footer.isHittable) { list.swipeUp() }
        tapWhenReady(footer)
        let sheet = app.navigationBars["Open a Guest Link"].waitForExistence(timeout: 5)
        app.terminate()
        launch(reset: true, extra: ["-uitest-demo"])
        let demo = element("demo.banner").waitForExistence(timeout: 10)
        let noEntry = !app.navigationBars["Macs"].buttons["Add"].exists && !app.buttons["Open a Guest Link"].exists
        let ok = sheet && demo && noEntry
        let detail = "checklist footer \(sheet ? "opens the guest sheet" : "did not open it"), "
            + "Demo Mode \(demo ? (noEntry ? "has no guest entry" : "shows a guest entry") : "did not start")"
        report("G4", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    // MARK: Plan 05-08: Shared with You and Settings > Guest Links

    private static let recentLabel = "my-mac, guest link, opened today"
    private var recentRow: XCUIElement { app.buttons[Self.recentLabel].firstMatch }
    private var sharedHeader: XCUIElement { app.staticTexts["Shared with You"].firstMatch }

    /// Types the link, connects, waits for the guest desktop, then returns to the Macs list (iPad: the sidebar stays).
    private func connectAndReturn() -> Bool {
        openGuestLinkSheet()
        tapWhenReady(field)
        field.typeText(Self.link)
        tapWhenReady(app.buttons["Check Link"])
        tapWhenReady(app.buttons["Connect"])
        let opened = element("desktop.stage").waitForExistence(timeout: 10)
        backToMacs()
        return opened
    }

    /// On screen by frame: iOS 26 list buttons can report isHittable false.
    private func onScreen(_ element: XCUIElement) -> Bool {
        element.exists && app.windows.firstMatch.frame.contains(CGPoint(x: element.frame.midX, y: element.frame.midY))
    }

    /// Shared with You is the last section, below the checklist: scroll until the element is on screen.
    @discardableResult
    private func reveal(_ element: XCUIElement) -> Bool {
        let list = app.collectionViews.firstMatch
        for _ in 0..<5 where !onScreen(element) { list.swipeUp() }
        return onScreen(element)
    }

    func testG5_RecentLinkReopens() {
        launchGuest()
        let hiddenWhenEmpty = !sharedHeader.exists
        let opened = connectAndReturn()
        let row = reveal(recentRow)
        let header = sharedHeader.exists
        let shown = row && header
        recentRow.tap()
        let reopened = element("desktop.stage").waitForExistence(timeout: 10)
        let ok = hiddenWhenEmpty && opened && shown && reopened
        let detail = "section \(hiddenWhenEmpty ? "hidden" : "shown") with no links, first open \(opened ? "ok" : "failed"), "
            + "row \(row ? "shows Mac and Opened today" : "missing"), header \(header ? "shown" : "missing"), tap \(reopened ? "reopens the guest desktop" : "opened nothing")"
        report("G5", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }
}
