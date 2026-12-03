import UIKit
import XCTest

/// Phase 3 desktop checklist rows the Simulator can cover, run only by scripts/desktop-ui-sim.sh against this Mac.
/// The script supplies the Mac's name at runtime; each row prints one `PORTTY-UI|device|row|result|detail` line with
/// no name in it. Methods run in name order and share the app's state on purpose.
///
/// SAFETY: no tap, drag, swipe, pinch or typeText on "desktop.stage" or the web view. The test Mac is the developer's
/// own Mac, so any input there acts on their real desktop. Later rows may touch the stage only after switching the
/// screen to View Only. No screenshots either: they would hold the real Mac's screen.
/// A locked Mac: the rows never touch the lock card, the password field or Unlock. The sheet presents itself once per
/// lock; the rows close it with Don't Unlock, which sends nothing to the Mac.
@MainActor
final class DesktopChecklistUITests: XCTestCase {
    let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        Self.skipQuiescence()
    }

    /// The live video keeps the app from reporting "animations complete", so every action would wait 60 s
    /// (same workaround as DeviceChecklistUITests). The rows wait for what they need explicitly.
    private static func skipQuiescence() {
        guard let cls = NSClassFromString("XCUIApplicationProcess") else { return }
        for name in ["shouldSkipPreEventQuiescence", "shouldSkipPostEventQuiescence"] {
            guard let method = class_getInstanceMethod(cls, NSSelectorFromString(name)) else { continue }
            let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
            method_setImplementation(method, imp_implementationWithBlock(yes))
        }
    }

    func testD1_DesktopRowFirst() {
        launch(reset: true)
        addTypedMac(mac)
        let row = desktopRow()
        let shown = row.waitForExistence(timeout: 20)
        if !shown { print(app.debugDescription) }
        // First cell of the Mac's section: no list cell sits between the Mac's header and the Desktop row.
        let header = app.staticTexts[mac]
        let first = shown && header.exists && !app.collectionViews.cells.allElementsBoundByIndex.contains {
            $0.frame.minY >= header.frame.maxY && $0.frame.maxY <= row.frame.minY + 1 && !$0.frame.contains(row.frame)
        }
        let detail = shown ? (first ? "Desktop row is the first row under the Mac" : "Desktop row is not first") : "no Desktop row within 20 s"
        report("D1", first ? "pass" : "fail", detail)
        XCTAssertTrue(first, detail)
    }

    func testD2_DesktopOnlyCopy() {
        activate()
        XCTAssertTrue(desktopRow().waitForExistence(timeout: 20), "no Desktop row")
        if app.staticTexts["Ready"].exists {
            report("D2", "skip", "Mac shares sessions; covered by DesktopRowPresentationTests")
            return
        }
        let label = app.staticTexts["No shared sessions"].exists
        let explanation = app.staticTexts["No sessions are shared from this Mac. Share a session in Portty on the Mac, then pull down to refresh."].exists
        let oldCopy = app.staticTexts["Nothing shared"].exists
        let ok = label && explanation && !oldCopy
        let detail = "desktop-only Mac: label \(label ? "No shared sessions" : "missing"), explanation \(explanation ? "shown" : "missing")\(oldCopy ? ", Phase 2 Nothing shared copy still shown" : "")"
        report("D2", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func testD3_OpensLive() {
        activate()
        let row = desktopRow()
        XCTAssertTrue(row.waitForExistence(timeout: 20), "no Desktop row")
        row.tap()  // the host list row, never the stage
        let status = app.staticTexts["desktop.status"]
        let opened = status.waitForExistence(timeout: 5)
        let connectingFirst = opened && (status.label == "Desktop · Connecting..." || element(labelContains: "Connecting to ").exists)
        let start = Date()
        var live = false
        var sheet = false
        while opened, Date().timeIntervalSince(start) < 30 {
            // A locked Mac reads Locked, not Live, and presents the unlock sheet once.
            if closeUnlockSheet() { sheet = true }
            if status.label == "Desktop · Live" || status.label == "Desktop · Locked" { live = true; break }
            usleep(250_000)
        }
        let seconds = Int(Date().timeIntervalSince(start).rounded())
        let locked = status.label == "Desktop · Locked"
        if locked {
            // Give the sheet its moment, then read (never tap) the lock card.
            let deadline = Date().addingTimeInterval(3)
            while !sheet, Date() < deadline { if closeUnlockSheet() { sheet = true }; usleep(250_000) }
        }
        let card = locked && app.descendants(matching: .any)["desktop.lockCard"].waitForExistence(timeout: 3)
        let ok = connectingFirst && live && (!locked || (sheet && card))
        let lockNote = locked
            ? ", Mac locked: sheet \(sheet ? "presented itself, closed with Don't Unlock" : "did not present"), lock card \(card ? "shown" : "missing")"
            : ""
        let detail = !opened ? "desktop screen did not open"
            : "opened into \(connectingFirst ? "Connecting" : "\"\(status.label)\""), \(live ? "\(locked ? "Locked" : "Live") after \(seconds) s" : "not Live after 30 s (last \"\(status.label)\")")\(lockNote)"
        report("D3", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// Sound starts muted, the Show list loads the Mac's list (a read-only request), and View Only is local to this
    /// device. No surface is picked and Unmute is not tapped. Names from the list are never printed.
    func testD3b_ToolbarChrome() {
        activate()
        let status = app.staticTexts["desktop.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5), "desktop screen not open")
        let sound = app.buttons["desktop.sound"]
        let muted = sound.waitForExistence(timeout: 5) && sound.label == "Unmute"
        let locked = isLocked()

        let loaded: Bool
        if locked {
            // Show is disabled while the Mac is locked (the Mac's barAvailability): check that, open nothing.
            loaded = showDisabledWhileLocked()
        } else {
            if device == "iPad" {
                tapWhenReady(app.buttons["desktop.show"])
            } else {
                tapWhenReady(app.buttons["desktop.options"])
                tapWhenReady(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Show...")).firstMatch)
            }
            let displays = element(labelContains: "Displays").waitForExistence(timeout: 5)
            let start = Date()
            while element(labelContains: "Loading...").exists, Date().timeIntervalSince(start) < 8 { usleep(250_000) }
            loaded = displays && !element(labelContains: "Loading...").exists
                && !element(labelContains: "Couldn't load the list").exists && element(labelContains: "Windows").exists
            // Closes the list without picking anything.
            tapWhenReady(app.buttons["Done"])
        }

        tapWhenReady(app.buttons["desktop.options"])
        tapWhenReady(element(labelContains: "View Only"))
        var viewOnly = false
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if status.label == (locked ? "Desktop · Locked · View Only" : "Desktop · Live · View Only") { viewOnly = true; break }
            usleep(250_000)
        }
        let ok = muted && loaded && viewOnly
        let show = locked ? (loaded ? "disabled while the Mac is locked (list not opened)" : "not disabled on a locked Mac") : (loaded ? "loaded" : "did not load")
        let detail = "sound \(muted ? "starts muted" : "not muted (\"\(sound.label)\")"), Show list \(show), View Only \(viewOnly ? "in the status line" : "not shown (\"\(status.label)\")")"
        report("D3b", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// Opens the Clipboard popover and reads its controls, then closes it. Taps neither action: Copy from Mac would read
    /// the real Mac's clipboard and Paste to Mac would write it. D3b left the screen in View Only, so Paste is disabled.
    func testD3c_ClipboardPopover() {
        activate()
        guard requireViewOnly("D3c") else { return }
        XCTAssertTrue(app.staticTexts["desktop.status"].waitForExistence(timeout: 5), "desktop screen not open")
        if isLocked() {
            // Clipboard is disabled while the Mac is locked: check that, open nothing.
            let disabled = clipboardDisabledWhileLocked()
            let detail = "Mac locked: Clipboard \(disabled ? "disabled as expected (popover not opened)" : "not disabled")"
            report("D3c", disabled ? "pass" : "fail", detail)
            XCTAssertTrue(disabled, detail)
            return
        }
        if device == "iPad" {
            tapWhenReady(app.buttons["desktop.clipboard"])
        } else {
            tapWhenReady(app.buttons["desktop.options"])
            tapWhenReady(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Clipboard...")).firstMatch)
        }
        let copy = app.buttons["desktop.clipboard.copy"]
        let opened = copy.waitForExistence(timeout: 5) && element(labelContains: "Clipboard").exists
        let copyEnabled = opened && copy.isEnabled
        // The system paste control may not carry the identifier; its label is the system's "Paste".
        let paste = app.buttons["desktop.clipboard.paste"].exists
            ? app.buttons["desktop.clipboard.paste"] : app.buttons.matching(NSPredicate(format: "label == %@", "Paste")).firstMatch
        let pasteViewOnly = paste.exists && !paste.isEnabled && element(labelContains: "Turn on Control to paste").exists
        // Close without acting: the popover's own dismiss region, never the stage.
        let dismiss = app.otherElements["PopoverDismissRegion"]
        if dismiss.exists { dismissAtTop(dismiss) } else { app.staticTexts["desktop.status"].tap() }
        let closed = XCTWaiter().wait(
            for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: copy)], timeout: 3) == .completed
        let ok = opened && copyEnabled && pasteViewOnly && closed
        let detail = "popover \(opened ? "opened" : "did not open"), Copy from Mac \(copyEnabled ? "enabled" : "missing or disabled"), Paste \(pasteViewOnly ? "disabled in View Only with its caption" : "not as expected (exists \(paste.exists), enabled \(paste.exists && paste.isEnabled))"), \(closed ? "closed" : "still open")"
        report("D3c", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// Desktop Options > Fit to Screen: its subtitle reads the zoom, and a tap fits the picture locally (the page sends
    /// nothing to the Mac) and shows the zoom HUD's "Fit". The row turns on View Only itself (it does not depend on D3b,
    /// which a locked Mac fails, and runs right after D3 for that reason) and never touches the stage.
    func testD3a_FitToScreen() {
        activate()
        let status = app.staticTexts["desktop.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5), "desktop screen not open")
        // View Only first (a native menu item, safe on a locked Mac too), so nothing here can reach the Mac as input.
        if !status.label.hasSuffix("View Only") {
            tapWhenReady(app.buttons["desktop.options"])
            tapWhenReady(element(labelContains: "View Only"))
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline, !status.label.hasSuffix("View Only") { usleep(250_000) }
        }
        guard requireViewOnly("D3a") else { return }
        tapWhenReady(app.buttons["desktop.options"])
        let fit = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Fit to Screen")).firstMatch
        let listed = fit.waitForExistence(timeout: 5) && element(labelContains: "Zoom 1×").exists
        if fit.exists { fit.tap() }
        // The HUD lives 1 s; waitForExistence first looks after 1 s, so poll at once.
        let hud = app.descendants(matching: .any)["desktop.zoomHUD"]
        var shown = false
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, !shown { shown = hud.exists && hud.label == "Zoom, fit to screen" }
        let viewOnly = status.label.hasSuffix("View Only")
        let ok = listed && shown && viewOnly
        let detail = "Fit to Screen \(listed ? "listed with Zoom 1×" : "missing or no subtitle"), HUD \(shown ? "shows Fit" : "not shown"), \(viewOnly ? "still View Only" : "not View Only (\"\(status.label)\")")"
        report("D3a", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// Desktop Options > Touch lists both modes and a switch shows its toast. In View Only, menu items only: the stage is
    /// never touched. Ends back on Trackpad, since the choice is remembered on this Simulator.
    func testD3d_TouchMode() {
        activate()
        let status = app.staticTexts["desktop.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5), "desktop screen not open")
        if !status.label.hasSuffix("View Only") {
            tapWhenReady(app.buttons["desktop.options"])
            tapWhenReady(element(labelContains: "View Only"))
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline, !status.label.hasSuffix("View Only") { usleep(250_000) }
        }
        guard requireViewOnly("D3d") else { return }
        func pick(_ item: String, toast: String) -> (listed: Bool, toasted: Bool) {
            tapWhenReady(app.buttons["desktop.options"])
            let both = element(labelContains: "Direct Touch").waitForExistence(timeout: 5)
                && element(labelContains: "Trackpad").exists && app.staticTexts["Touch"].exists
            tapWhenReady(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", item)).firstMatch)
            return (both, element(labelContains: toast).waitForExistence(timeout: 2))
        }
        let direct = pick("Direct Touch", toast: "Direct touch: tap where you want to click.")
        let trackpad = pick("Trackpad", toast: "Trackpad: drag to move the pointer, tap to click.")
        let viewOnly = status.label.hasSuffix("View Only")
        let ok = direct.listed && direct.toasted && trackpad.toasted && viewOnly
        let detail = "Touch section \(direct.listed ? "lists Trackpad and Direct Touch" : "missing"), Direct Touch toast \(direct.toasted ? "shown" : "not shown"), Trackpad toast \(trackpad.toasted ? "shown" : "not shown"), \(viewOnly ? "still View Only" : "not View Only")"
        report("D3d", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// View Only hides the Keyboard toggle and Send Keys everywhere (CONTEXT D-20): no toolbar toggle, no iPad Send Keys
    /// item, no Send Keys in Desktop Options. Reads only; the menu closes with Fit to Screen, which is local (as D3a).
    func testD3e_ViewOnlyHidesKeyboardAndSendKeys() {
        activate()
        let status = app.staticTexts["desktop.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5), "desktop screen not open")
        if !status.label.hasSuffix("View Only") {
            tapWhenReady(app.buttons["desktop.options"])
            tapWhenReady(element(labelContains: "View Only"))
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline, !status.label.hasSuffix("View Only") { usleep(250_000) }
        }
        guard requireViewOnly("D3e") else { return }
        let noToggle = !app.buttons["desktop.keyboard"].exists && !app.buttons["Show Keyboard"].exists
        let noToolbarSendKeys = !app.buttons["desktop.sendKeys"].exists
        tapWhenReady(app.buttons["desktop.options"])
        let menuOpen = element(labelContains: "Fit to Screen").waitForExistence(timeout: 5)
        let noMenuSendKeys = !element(labelContains: "Send Keys").exists
        tapWhenReady(element(labelContains: "Fit to Screen"))
        let viewOnly = status.label.hasSuffix("View Only")
        let ok = noToggle && noToolbarSendKeys && menuOpen && noMenuSendKeys && viewOnly
        let detail = "Keyboard toggle \(noToggle ? "hidden" : "shown"), toolbar Send Keys \(noToolbarSendKeys ? "hidden" : "shown"), Desktop Options \(menuOpen ? (noMenuSendKeys ? "has no Send Keys" : "lists Send Keys") : "did not open"), \(viewOnly ? "still View Only" : "not View Only")"
        report("D3e", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func testD4_BackToMacs() {
        activate()
        let back = app.navigationBars.buttons["BackButton"].exists
            ? app.navigationBars.buttons["BackButton"] : app.navigationBars.buttons.element(boundBy: 0)
        tapWhenReady(back)
        let macs = app.navigationBars["Macs"].waitForExistence(timeout: 5)
        report("D4", macs ? "pass" : "fail", macs ? "Back returns to Macs" : "Macs list not shown after Back")
        XCTAssertTrue(macs, "Macs list not shown after Back")
    }

    // MARK: Helpers

    /// The unlock sheet presents itself once per lock. Closes it with Don't Unlock (sends nothing); never touches the
    /// password field or Unlock. True when it was up.
    @discardableResult
    private func closeUnlockSheet() -> Bool {
        let dont = app.buttons["Don't Unlock"]
        guard dont.exists else { return false }
        dont.tap()
        _ = XCTWaiter().wait(
            for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: dont)], timeout: 3)
        return true
    }

    private func isLocked() -> Bool {
        closeUnlockSheet()
        return app.staticTexts["desktop.status"].label.contains("Locked")
    }

    /// Reads whether a Desktop Options item (iPhone) or a toolbar button (iPad) is disabled, and leaves the menu closed
    /// with Fit to Screen, which is local. A disabled menu item keeps the menu open when tapped, so it is never tapped.
    private func disabledWhileLocked(ipadButton: String, menuItem: String) -> Bool {
        if device == "iPad" {
            let button = app.buttons[ipadButton]
            return button.waitForExistence(timeout: 5) && !button.isEnabled
        }
        tapWhenReady(app.buttons["desktop.options"])
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", menuItem)).firstMatch
        let disabled = item.waitForExistence(timeout: 5) && !item.isEnabled
        tapWhenReady(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Fit to Screen")).firstMatch)
        return disabled
    }

    private func showDisabledWhileLocked() -> Bool { disabledWhileLocked(ipadButton: "desktop.show", menuItem: "Show...") }

    private func clipboardDisabledWhileLocked() -> Bool {
        disabledWhileLocked(ipadButton: "desktop.clipboard", menuItem: "Clipboard...")
    }

    /// Rows after D3b act only in View Only, so nothing they do can reach the real Mac as input. Otherwise the row fails
    /// without tapping anything.
    private func requireViewOnly(_ row: String) -> Bool {
        let status = app.staticTexts["desktop.status"]
        guard status.waitForExistence(timeout: 5), status.label.hasSuffix("View Only") else {
            let detail = "not run: the screen is not in View Only (\"\(status.exists ? status.label : "no status")\")"
            report(row, "fail", detail)
            XCTFail(detail)
            return false
        }
        return true
    }

    /// A popover's dismiss region covers the stage: tap it over the navigation bar, never over the picture (the stage
    /// sits below the bar). Not the status bar: the system takes that tap and the popover stays open. A popover that lets
    /// navigation bar taps through (iPhone) gets a tap in the bottom safe area, which the stage does not reach either.
    private func dismissAtTop(_ region: XCUIElement) {
        let frame = region.frame
        let bar = app.navigationBars.firstMatch.frame
        let dy = (bar.midY - frame.minY) / max(frame.height, 1)
        region.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: min(max(dy, 0.005), 0.2))).tap()
        guard region.waitForExistence(timeout: 1) else { return }
        region.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: (frame.height - 6) / max(frame.height, 1))).tap()
    }

    private var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    private var mac: String { env("PORTTY_UI_MAC") }

    private var displayName: String { String(mac.split(separator: ".").first ?? "") }

    private func desktopRow() -> XCUIElement {
        app.buttons["Desktop, \(displayName)"]
    }

    private func report(_ row: String, _ result: String, _ detail: String) {
        print("PORTTY-UI|\(device)|\(row)|\(result)|\(detail)")
    }

    private func env(_ key: String) -> String {
        ProcessInfo.processInfo.environment[key] ?? ""
    }

    private func launch(reset: Bool) {
        app.launchArguments = reset ? ["-uitest-reset"] : []
        app.launch()
        XCTAssertTrue(app.navigationBars["Macs"].waitForExistence(timeout: 15))
    }

    /// Attach to the running app, or start it with its cache (never a reset) if an earlier row failed and quit.
    private func activate() {
        if app.state == .notRunning {
            launch(reset: false)
        } else {
            app.activate()
        }
    }

    private func element(labelContains text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func tapWhenReady(_ element: XCUIElement, timeout: TimeInterval = 10) {
        // The hierarchy helps a failed run; the script redacts names from the log.
        if !element.waitForExistence(timeout: timeout) { print(app.debugDescription) }
        XCTAssertTrue(element.exists, "\(element) missing")
        element.tap()
    }

    private func addTypedMac(_ name: String) {
        XCTAssertFalse(name.isEmpty, "the script passed no name")
        app.navigationBars["Macs"].buttons["Add Mac"].tap()
        tapWhenReady(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Type a Mac name")).firstMatch)
        let field = app.textFields.firstMatch
        tapWhenReady(field)
        field.typeText(name)
        app.collectionViews.buttons["Add Mac"].tap()
        XCTAssertTrue(app.navigationBars["Macs"].waitForExistence(timeout: 5))
    }
}
