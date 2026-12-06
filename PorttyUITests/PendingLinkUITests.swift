import XCTest

/// Plan 05-10: the link the share extension saved, shown first on the Macs list. The app plants the pending item itself
/// (`-uitest-pending-link`, `-uitest-pending-corrupt`) because XCUITest cannot drive another app's share sheet; the
/// guest Mac is a scripted share server, never a real Mac. Needs the Keychain:
/// `UI_NO_MAC=1 UI_SIGN=adhoc scripts/ui-sim.sh both -only-testing:PorttyUITests/PendingLinkUITests`.
final class PendingLinkUITests: PorttyUITestCase {
    /// The approved non-routable example name; test targets only.
    private static let link = "https://my-mac.tailnet.ts.net:7444/desktop/guest/?cap=uitest-token-2"
    private static let base = ["-uitest-fixture", "firstrun-online", "-uitest-guest", "waiting"]

    private var title: XCUIElement { element(labelContains: "Share Desktop link for my-mac") }
    private var notice: XCUIElement { element(labelContains: "Couldn't read a shared link") }
    private var connect: XCUIElement { app.buttons["Connect"].firstMatch }
    private var dismiss: XCUIElement { app.buttons["Dismiss Link"].firstMatch }
    private var stage: XCUIElement { element("desktop.stage") }

    private func launchPending(_ extra: [String] = []) {
        launch(reset: true, extra: Self.base + ["-uitest-pending-link", Self.link] + extra)
    }

    /// iOS 26 list buttons can report isHittable false: tap the centre of the frame.
    private func tapFrame(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 5), "\(element) missing")
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    private func finish(_ row: String, _ ok: Bool, _ detail: String) {
        report(row, ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func testPL1_PendingConnects() {
        launchPending()
        let shown = title.waitForExistence(timeout: 10)
        // Give an unwanted open a moment to happen.
        let waited = !stage.waitForExistence(timeout: 2)
        tapFrame(connect)
        let opened = stage.waitForExistence(timeout: 10)
        backToMacs()
        let gone = waitForNonExistence(title, timeout: 5)
        let list = app.collectionViews.firstMatch
        let recent = app.buttons["my-mac, guest link, opened today"].firstMatch
        for _ in 0..<5 where !recent.exists { list.swipeUp() }
        let recentShown = recent.exists && app.staticTexts["Shared with You"].exists
        finish("PL1", shown && waited && opened && gone && recentShown,
               "section \(shown ? "shown" : "missing"), \(waited ? "nothing opened on its own" : "opened without a tap"), "
                   + "Connect \(opened ? "opens the guest desktop" : "opened nothing"), section \(gone ? "gone" : "still shown"), "
                   + "Shared with You \(recentShown ? "lists my-mac" : "missing")")
    }

    func testPL2_DismissLink() {
        launchPending()
        let shown = title.waitForExistence(timeout: 10)
        tapFrame(dismiss)
        let gone = waitForNonExistence(title, timeout: 5)
        let noRecent = !app.staticTexts["Shared with You"].exists && !stage.exists
        finish("PL2", shown && gone && noRecent,
               "section \(shown ? "shown" : "missing"), Dismiss Link \(gone ? "removes it" : "left it"), "
                   + "recents \(noRecent ? "untouched" : "gained a row or a desktop opened")")
    }

    func testPL3_DemoModeShowsExitFirst() {
        launchPending(["-uitest-demo"])
        let shown = title.waitForExistence(timeout: 10) && element("demo.banner").exists
        let exitFirst = element(labelContains: "Exit Demo to connect.").exists
        let noConnect = !connect.exists
        finish("PL3", shown && exitFirst && noConnect,
               "section \(shown ? "shown in Demo" : "missing"), body \(exitFirst ? "says Exit Demo to connect" : "missing"), "
                   + "Connect \(noConnect ? "absent" : "offered")")
    }

    func testPL4_RelaunchKeepsPendingAndNeverConnects() {
        launchPending()
        let planted = title.waitForExistence(timeout: 10)
        app.terminate()
        launch(reset: false, extra: Self.base)
        let again = title.waitForExistence(timeout: 10)
        let onList = app.navigationBars["Macs"].exists && !stage.waitForExistence(timeout: 2)
        finish("PL4", planted && again && onList,
               "first launch \(planted ? "shows it" : "missing"), relaunch \(again ? "shows it again" : "lost it"), "
                   + "\(onList ? "stays on the Macs list" : "opened a guest screen")")
    }

    func testPL5_UnreadablePendingShowsNotice() {
        launch(reset: true, extra: Self.base + ["-uitest-pending-corrupt"])
        let shown = notice.waitForExistence(timeout: 10)
            && element(labelContains: "couldn't be read. Share it to Portty again.").exists
        let controls = dismiss.exists && !connect.exists
        app.terminate()
        launch(reset: false, extra: Self.base)
        let kept = notice.waitForExistence(timeout: 10)
        tapFrame(dismiss)
        let gone = waitForNonExistence(notice, timeout: 5)
        app.terminate()
        launch(reset: false, extra: Self.base)
        let stayedGone = !notice.waitForExistence(timeout: 3)
        finish("PL5", shown && controls && kept && gone && stayedGone,
               "notice \(shown ? "shown" : "missing"), \(controls ? "Dismiss Link only" : "wrong buttons"), "
                   + "relaunch \(kept ? "keeps it" : "dropped it"), Dismiss Link \(gone && stayedGone ? "deletes it" : "left it")")
    }
}
