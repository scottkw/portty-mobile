import UIKit
import XCTest

/// Phase 3 desktop checklist rows the Simulator can cover, run only by scripts/desktop-ui-sim.sh against this Mac.
/// The script supplies the Mac's name at runtime; each row prints one `PORTTY-UI|device|row|result|detail` line with
/// no name in it. Methods run in name order and share the app's state on purpose.
///
/// SAFETY: no tap, drag, swipe, pinch or typeText on "desktop.stage" or the web view. The test Mac is the developer's
/// own Mac, so any input there acts on their real desktop. The one exception is D8's single tap, made only after the
/// screen reads View Only (the page drops it). On the key row only Control (arm, disarm) and Hide Keyboard are tapped,
/// and no Send Keys item is ever chosen. Screenshots (D13, D16, D17) hold the Mac's name and screen: Claude reviews
/// them for secrets and deletes them; they are never committed.
/// A locked Mac: the rows never touch the lock card, the password field or Unlock. The sheet presents itself once per
/// lock; the rows close it with Don't Unlock, which sends nothing to the Mac.
@MainActor
final class DesktopChecklistUITests: XCTestCase {
    let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        Self.skipQuiescence()
        addTeardownBlock { @MainActor in
            if Self.clipNeedsRestore, Self.macRequest("clip-restore") == "ok" { Self.clipNeedsRestore = false }
        }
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
        if !shown { dumpIdentifiers() }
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
        checkFitToScreen("D3a")
    }

    /// The Fit to Screen check, shared by D3a and D15.
    private func checkFitToScreen(_ row: String) {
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
        guard requireViewOnly(row) else { return }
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
        report(row, ok ? "pass" : "fail", detail)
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
        // Plan 04-08 (CONTEXT D-01): at regular width the desktop opens beside the sidebar, with no pushed screen and no
        // Back button, so a visible sidebar is being back at Macs (the first bar button there would be Add Mac).
        if app.descendants(matching: .any)["workspace.sidebar"].exists {
            let macs = app.navigationBars["Macs"].exists
            report("D4", macs ? "pass" : "fail", macs ? "Macs sidebar shown beside the desktop (no Back at regular width)" : "Macs sidebar not shown")
            XCTAssertTrue(macs, "Macs sidebar not shown")
            return
        }
        let back = app.navigationBars.buttons["BackButton"].exists
            ? app.navigationBars.buttons["BackButton"] : app.navigationBars.buttons.element(boundBy: 0)
        tapWhenReady(back)
        let macs = app.navigationBars["Macs"].waitForExistence(timeout: 5)
        report("D4", macs ? "pass" : "fail", macs ? "Back returns to Macs" : "Macs list not shown after Back")
        XCTAssertTrue(macs, "Macs list not shown after Back")
    }

    // MARK: Plan 03-17 rows (D5 to D17)
    // XCTest runs methods in name order and "testD10" sorts before "testD1_", so rows D10 to D17 are "testDx..".

    /// D5: a fresh visit (D4 went back to Macs) starts muted, and the first picture shows the sound hint.
    func testD5_FirstPictureMuted() {
        activate()
        let row = desktopRow()
        XCTAssertTrue(row.waitForExistence(timeout: 20), "no Desktop row")
        row.tap()  // the host list row, never the stage
        let hint = app.staticTexts["Sound is off. Tap Unmute to hear this Mac."]
        let seen = poll(40) { self.closeUnlockSheet(); return hint.exists }
        let sound = app.buttons["desktop.sound"]
        let muted = sound.waitForExistence(timeout: 5) && sound.label == "Unmute"
        let ok = seen && muted
        let detail = "sound hint \(seen ? "shown with the first picture" : "not shown within 40 s"), Sound button \(muted ? "reads Unmute" : "reads \"\(sound.label)\"")"
        report("D5", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// D6: Unmute turns sound on (local playback only), Mute turns it off. Toolbar only.
    func testD6_UnmuteAndMute() {
        activate()
        let sound = app.buttons["desktop.sound"]
        tapWhenReady(sound)
        let on = poll(5) { sound.label == "Mute" }
        let unavailable = element(labelContains: "Sound isn't available").exists
        if on { sound.tap() }
        let off = on && poll(5) { sound.label == "Unmute" }
        let ok = on && off
        let detail = "Unmute \(on ? "turned sound on (Mute shown)" : (unavailable ? "answered sound unavailable" : "did not turn sound on")), Mute \(off ? "turned it off (Unmute shown)" : "not checked or did not turn it off")"
        report("D6", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// D7: sound on, then Home for 10 s and back: the screen shows Connecting, then Live, and sound is muted again.
    func testD7_RemuteAfterBackground() {
        activate()
        let sound = app.buttons["desktop.sound"]
        XCTAssertTrue(sound.waitForExistence(timeout: 5), "no Sound button")
        if sound.label == "Unmute" { sound.tap() }
        let unmuted = poll(5) { sound.label == "Mute" }
        XCUIDevice.shared.press(.home)
        sleep(10)
        app.activate()
        let status = app.staticTexts["desktop.status"]
        var connecting = false
        let live = poll(40) {
            self.closeUnlockSheet()
            let label = status.exists ? status.label : ""
            if label.hasPrefix("Desktop · Connecting") || self.element(labelContains: "Connecting to ").exists { connecting = true }
            return connecting && (label.hasPrefix("Desktop · Live") || label.hasPrefix("Desktop · Locked"))
        }
        let remuted = sound.exists && sound.label == "Unmute"
        let ok = unmuted && connecting && live && remuted
        let detail = "sound \(unmuted ? "on" : "not on") before Home, back from 10 s in the background: \(connecting ? "Connecting" : "no Connecting"), \(live ? "then Live" : "not Live within 40 s (\"\(status.label)\")"), Sound button \(remuted ? "reads Unmute again" : "reads \"\(sound.label)\"")"
        report("D7", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// D8: View Only first, then one tap at the centre of the stage. The page drops it (nothing reaches the Mac) and the
    /// View Only toast shows. This is the only stage tap in the class.
    func testD8_ViewOnlyBlocksStageTap() {
        activate()
        setViewOnly()
        guard requireViewOnly("D8") else { return }
        closeUnlockSheet()
        let stage = app.descendants(matching: .any)["desktop.stage"]
        XCTAssertTrue(stage.waitForExistence(timeout: 5), "no stage")
        // SAFETY: re-read the mode right before the tap; anything but View Only taps nothing.
        guard app.staticTexts["desktop.status"].label.hasSuffix("View Only") else {
            report("D8", "fail", "not run: left View Only before the tap")
            return XCTFail("left View Only before the tap")
        }
        stage.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let toast = app.staticTexts["View Only. Switch to Control in Desktop Options to click and type."]
        let shown = poll(3) { toast.exists }
        let detail = "View Only stage tap: toast \(shown ? "shown, input dropped" : "not shown")"
        report("D8", shown ? "pass" : "fail", detail)
        XCTAssertTrue(shown, detail)
    }

    /// D9: Direct Touch shows its toast and survives a relaunch; the row ends back on Trackpad. Menu items only.
    func testD9_DirectTouchPersists() {
        activate()
        setViewOnly()
        guard requireViewOnly("D9") else { return }
        let direct = pickMenuItem("Direct Touch", toast: "Direct touch: tap where you want to click.")
        app.terminate()
        launch(reset: false)
        guard openDesktop("D9") else { return }
        setViewOnly()  // a new connection starts in Control
        guard requireViewOnly("D9") else { return }
        tapWhenReady(app.buttons["desktop.options"])
        let directItem = menuButton("Direct Touch")
        let trackpadItem = menuButton("Trackpad")
        let kept = directItem.waitForExistence(timeout: 5) && isChecked(directItem) && !isChecked(trackpadItem)
        tapWhenReady(trackpadItem)
        let back = poll(3) { self.app.staticTexts["Trackpad: drag to move the pointer, tap to click."].exists }
        let ok = direct && kept && back
        let detail = "Direct Touch toast \(direct ? "shown" : "not shown"), after relaunch Direct Touch \(kept ? "still checked" : "not checked"), back to Trackpad \(back ? "with its toast" : "without its toast")"
        report("D9", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// D10: the Show list loads Displays within 5 s. If the Mac lists a window, the row shows the first one ("Showing
    /// ..."), and D14 returns to a display. Names are never printed.
    func testDx10_ShowList() {
        activate()
        guard !skipIfLocked("D10") else { return }
        openShowList()
        let displays = app.buttons.matching(identifier: "desktop.surface.display")
        let listed = poll(5) { displays.count > 0 }
        let count = displays.count  // read before a pick closes the list
        let window = app.buttons.matching(identifier: "desktop.surface.window").firstMatch
        var picked = "no window listed"
        var ok = listed
        if listed, window.exists {
            window.tap()
            let switched = poll(7) { self.toastBeginning("Showing ").exists }
            picked = switched ? "first window shown (Showing toast)" : "picked the first window, no Showing toast"
            ok = switched
        } else {
            tapWhenReady(app.buttons["Done"])
        }
        let detail = "Displays \(listed ? "listed \(count) within 5 s" : "not listed within 5 s"), \(picked)"
        report("D10", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// D11: Copy from Mac. The Mac clipboard is saved, set to a random marker, copied, and restored in D12 or tearDown.
    func testDx11_CopyFromMac() {
        activate()
        guard !skipIfLocked("D11") else { return }
        XCTAssertEqual(mac("clip-save"), "ok", "Mac clipboard not saved")
        Self.clipNeedsRestore = true
        let value = "portty-ui-\(randomWord())"
        XCTAssertEqual(mac("clip-set \(value)"), "ok", "Mac clipboard not set")
        openClipboard()
        tapWhenReady(app.buttons["desktop.clipboard.copy"])
        let copied = app.staticTexts["Copied from Mac"]
        let approval = element(labelContains: "Waiting for approval at the Mac")
        _ = poll(25) { copied.exists || approval.exists }
        if approval.exists {
            // A macOS prompt at the Mac is never answered from here.
            report("D11", "skip", "macOS asked for approval at the Mac; left unanswered (device or user item)")
            return
        }
        let toast = copied.exists
        // iOS may refuse the runner (a background app) the pasteboard; then the toast is the check and plan 03-18 reads it.
        let pasted = UIPasteboard.general.string
        let matches = pasted == value
        let ok = toast && (pasted == nil || matches)
        let board = pasted == nil ? "not readable from the test runner" : (matches ? "holds the Mac's text" : "holds other text")
        let detail = "Copy from Mac: toast \(toast ? "Copied from Mac" : "not shown"), device pasteboard \(board)"
        report("D11", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// D12: Paste to Mac in Control (no stage tap follows). The Mac clipboard gets a marker, the device pasteboard
    /// another; the paste must carry the device's marker over. The Mac clipboard is restored whatever happens.
    func testDx12_PasteToMac() {
        activate()
        guard !skipIfLocked("D12") else { return }
        defer {
            if Self.clipNeedsRestore, mac("clip-restore") == "ok" { Self.clipNeedsRestore = false }
        }
        XCTAssertEqual(mac("clip-save"), "ok", "Mac clipboard not saved")
        Self.clipNeedsRestore = true
        let macMarker = "portty-ui-\(randomWord())"
        let deviceMarker = "portty-ui-\(randomWord())"
        XCTAssertEqual(mac("clip-set \(macMarker)"), "ok", "Mac clipboard not set")
        setControl()
        UIPasteboard.general.string = deviceMarker
        // A pasteboard sync between the Simulator and the Mac would pass this row without the app: rule it out first.
        let noSync = mac("clip-get") == macMarker
        openClipboard()
        let paste = app.buttons["desktop.clipboard.paste"].exists
            ? app.buttons["desktop.clipboard.paste"] : app.buttons.matching(NSPredicate(format: "label == %@", "Paste")).firstMatch
        tapWhenReady(paste)
        let sent = poll(25) { self.toastBeginning("Sent to the Mac's clipboard").exists }
        let arrived = sent && poll(5) { self.mac("clip-get") == deviceMarker }
        let restored = mac("clip-restore") == "ok"
        if restored { Self.clipNeedsRestore = false }
        let ok = noSync && sent && arrived && restored
        let detail = "Paste to Mac: \(noSync ? "" : "Simulator pasteboard syncs with the Mac (check invalid), ")sent toast \(sent ? "shown" : "not shown"), Mac clipboard \(arrived ? "holds the device's text" : "does not hold the device's text"), Mac clipboard \(restored ? "restored" : "NOT restored")"
        report("D12", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// D13: Show Keyboard brings up the key row with every key. Only Control is tapped (arm, disarm), then Hide
    /// Keyboard. No other key is tapped: each one would reach the Mac.
    func testDx13_KeyRow() {
        activate()
        setControl()
        guard !app.staticTexts["desktop.status"].label.hasSuffix("View Only") else {
            report("D13", "skip", "the Mac allows viewing only, so there is no keyboard")
            return
        }
        tapWhenReady(app.buttons["desktop.keyboard"])
        let ids = ["escape", "tab", "ctrl", "opt", "cmd", "left", "up", "down", "right", "sendKeys", "hide"]
        let labels = ["Escape", "Tab", "Control", "Option", "Command", "Left Arrow", "Up Arrow", "Down Arrow", "Right Arrow", "Send Keys", "Hide Keyboard"]
        let ctrl = app.buttons["desktop.keyrow.ctrl"]
        let up = ctrl.waitForExistence(timeout: 5) && settled(ctrl)
        let missing = zip(ids, labels).filter { id, label in
            let key = app.buttons["desktop.keyrow.\(id)"]
            return !key.exists || key.label != label
        }.map(\.1)
        shot("desk-d13-keyrow")
        var armed = false
        var disarmed = false
        if up, ctrl.isHittable {
            ctrl.tap()
            armed = poll(2) { (ctrl.value as? String) == "armed" }
            ctrl.tap()
            disarmed = poll(2) { (ctrl.value as? String) != "armed" }
        }
        tapWhenReady(app.buttons["desktop.keyrow.hide"])
        let hidden = poll(3) { !ctrl.exists }
        let ok = up && missing.isEmpty && armed && disarmed && hidden
        let detail = "key row \(up ? (missing.isEmpty ? "shows all 11 keys" : "misses \(missing.joined(separator: ", "))") : "did not appear"), Control \(armed ? "armed" : "not armed") then \(disarmed ? "disarmed" : "still armed"), Hide Keyboard \(hidden ? "closed it" : "did not close it")"
        report("D13", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// D14: Send Keys lists its six items and Lock Screen's subtitle; the menu closes without a choice. In a window share
    /// (from D10) every item is disabled with the caption, and the row then shows a display again.
    func testDx14_SendKeysMenu() {
        activate()
        guard !skipIfLocked("D14") else { return }
        setControl()
        guard !app.staticTexts["desktop.status"].label.hasSuffix("View Only") else {
            report("D14", "skip", "the Mac allows viewing only, so there is no Send Keys")
            return
        }
        if device == "iPad" {
            tapWhenReady(app.buttons["desktop.sendKeys"])
        } else {
            tapWhenReady(app.buttons["desktop.options"])
            tapWhenReady(menuButton("Send Keys"))
        }
        let titles = ["Cmd+Tab", "Cmd+Space", "Mission Control", "Previous Space", "Next Space", "Lock Screen..."]
        _ = menuButton(titles[0]).waitForExistence(timeout: 5)
        let items = titles.map { menuButton($0) }
        let listed = items.allSatisfy(\.exists)
        if !listed { dumpIdentifiers() }
        let subtitle = element(labelContains: "Ctrl+Cmd+Q").exists
        let caption = element(labelContains: "Not available in a window share. Show a display to use these.").exists
        // Read every item's state while the menu is still open.
        let allDisabled = listed && items.allSatisfy { !$0.isEnabled }
        let allEnabled = listed && items.allSatisfy(\.isEnabled)
        dismissMenu()
        let closed = poll(3) { !items[0].exists }
        var share = "display shown, items enabled"
        var shareOK = allEnabled
        if caption {
            share = "window share: \(allDisabled ? "every item disabled with the caption" : "items not all disabled")"
            shareOK = allDisabled
            openShowList()
            let display = app.buttons.matching(identifier: "desktop.surface.display").firstMatch
            if display.waitForExistence(timeout: 5) {
                display.tap()
                let back = poll(7) { self.toastBeginning("Showing ").exists }
                share += back ? ", back to a display (Showing toast)" : ", no Showing toast after picking a display"
                shareOK = shareOK && back
            } else {
                share += ", no display listed"
                shareOK = false
            }
        }
        let ok = listed && subtitle && closed && shareOK
        let detail = "Send Keys \(listed ? "lists all six items" : "misses items"), Lock Screen subtitle \(subtitle ? "Ctrl+Cmd+Q" : "missing"), \(share), menu \(closed ? "closed without a choice" : "still open")"
        report("D14", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// D15: Fit to Screen and its HUD, the same check as D3a (View Only first, never the stage).
    func testDx15_FitToScreen() {
        checkFitToScreen("D15")
    }

    /// D16 (narrow iPhone only): the key row scrolls, Hide Keyboard stays pinned, and no key is clipped or shrunk. The
    /// scroll starts in the row's top padding, above the keys, so no key can fire.
    func testDx16_NarrowKeyRow() {
        guard env("PORTTY_UI_NARROW") == "1" else {
            report("D16", "skip", "runs only on the narrowest iPhone (desktop-ui-sim.sh narrow)")
            return
        }
        launch(reset: true)
        addTypedMac(mac)
        guard openDesktop("D16") else { return }
        guard !app.staticTexts["desktop.status"].label.hasSuffix("View Only") else {
            report("D16", "skip", "the Mac allows viewing only, so there is no keyboard")
            return
        }
        tapWhenReady(app.buttons["desktop.keyboard"])
        let ids = ["escape", "tab", "ctrl", "opt", "cmd", "left", "up", "down", "right", "sendKeys"]
        let widths: [CGFloat] = [40, 40, 40, 40, 40, 36, 36, 36, 36, 44]
        let keys = ids.map { app.buttons["desktop.keyrow.\($0)"] }
        let hide = app.buttons["desktop.keyrow.hide"]
        let up = keys[0].waitForExistence(timeout: 5) && settled(keys[0])
        let scroller = app.scrollViews.containing(.button, identifier: "desktop.keyrow.escape").firstMatch
        guard up, scroller.exists, hide.exists else {
            report("D16", "fail", "key row did not appear")
            return XCTFail("key row did not appear")
        }
        let row = scroller.frame
        let width = app.windows.firstMatch.frame.width
        func inRow(_ f: CGRect) -> Bool { f.minY >= row.minY - 0.5 && f.maxY <= row.maxY + 0.5 }
        func sized() -> Bool { zip(keys, widths).allSatisfy { abs($0.frame.width - $1) < 0.5 } }
        let hideBefore = hide.frame
        let startOK = keys.allSatisfy { inRow($0.frame) } && sized() && keys[0].frame.minX >= row.minX - 0.5
            && hideBefore.minX >= row.maxX - 0.5 && hideBefore.maxX <= width + 0.5
        let overflows = keys.last!.frame.maxX > row.maxX + 0.5
        shot("desk-d16-keyrow-start")
        // Drag right to left along the 4 pt top padding; refuse if either end lands on a key.
        let y = row.minY + 2
        let from = CGPoint(x: row.maxX - 8, y: y)
        let to = CGPoint(x: row.minX + 8, y: y)
        let clear = !keys.contains { $0.frame.contains(from) || $0.frame.contains(to) }
        var endOK = false
        if clear {
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: from.x, dy: from.y))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: to.x, dy: to.y)))
            _ = settled(keys.last!)
            endOK = keys.allSatisfy { inRow($0.frame) } && sized() && keys.last!.frame.maxX <= row.maxX + 0.5
                && hide.frame == hideBefore
        }
        shot("desk-d16-keyrow-end")
        tapWhenReady(hide)
        let ok = startOK && clear && endOK
        let detail = "\(Int(width)) pt wide: row \(overflows ? "overflows and scrolls" : "fits without scrolling"), at start \(startOK ? "keys inside the row at full width, first key whole, Hide pinned at the trailing edge" : "keys clipped, shrunk or Hide misplaced"), after scrolling \(clear ? (endOK ? "last key whole, widths kept, Hide unmoved" : "a key clipped or shrunk, or Hide moved") : "not scrolled (the drag would touch a key)")"
        report("D16", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// D17 (iPhone): largest accessibility text size in landscape. Screenshots of the Connecting card and of the stage
    /// with the keyboard up, for the UI-SPEC long-text backstop review. Claude reviews and then deletes them (they show
    /// the Mac's name and screen).
    func testDx17_LargestTextLandscape() {
        guard device == "iPhone" else {
            report("D17", "skip", "iPhone landscape row")
            return
        }
        app.terminate()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(app.navigationBars["Macs"].waitForExistence(timeout: 15))
        let row = desktopRow()
        XCTAssertTrue(row.waitForExistence(timeout: 20), "no Desktop row")
        row.tap()
        let card = poll(10) { self.element(labelContains: "Connecting to ").exists }
        // Let the push and the rotation finish drawing; the card stays until the first picture.
        usleep(600_000)
        if card { shot("desk-d17-connecting-ax-landscape") }
        let status = app.staticTexts["desktop.status"]
        let live = poll(40) {
            self.closeUnlockSheet()
            return status.exists && (status.label.hasPrefix("Desktop · Live") || status.label.hasPrefix("Desktop · Locked"))
        }
        var keyboard = false
        let toggle = app.buttons["desktop.keyboard"]
        if live, toggle.waitForExistence(timeout: 5) {
            toggle.tap()
            keyboard = app.buttons["desktop.keyrow.hide"].waitForExistence(timeout: 5) && settled(app.buttons["desktop.keyrow.hide"])
        }
        shot("desk-d17-stage-ax-landscape")
        if keyboard { app.buttons["desktop.keyrow.hide"].tap() }
        let ok = card && live && keyboard
        let detail = "AX XXXL landscape: Connecting card \(card ? "captured" : "not seen"), \(live ? "Live" : "not Live within 40 s"), stage \(keyboard ? "captured with the keyboard up" : "captured without the keyboard"); screenshots reviewed by hand"
        report("D17", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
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

    /// Identifiers only, for a failed run: they are app-chosen strings such as desktop.status and never hold a Mac
    /// display or window name, which the full hierarchy would (IN-02).
    private func dumpIdentifiers() {
        let ids = app.descendants(matching: .any).allElementsBoundByIndex.map(\.identifier).filter { !$0.isEmpty }
        print("visible identifiers: \(ids.joined(separator: ", "))")
    }

    private func tapWhenReady(_ element: XCUIElement, timeout: TimeInterval = 10) {
        if !element.waitForExistence(timeout: timeout) { dumpIdentifiers() }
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

    // MARK: Plan 03-17 helpers

    /// Set by a row that changed the Mac clipboard; the teardown block from setUp restores it (clip-restore) if the row
    /// stopped before doing so.
    private static var clipNeedsRestore = false

    /// Re-checks `condition` until it holds or `seconds` pass (no 1 s first wait, so short toasts are caught).
    private func poll(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            if condition() { return true }
            usleep(150_000)
        } while Date() < deadline
        return false
    }

    /// A Desktop Options or Send Keys menu item by its title, never a key row key (the key row has a Control key and a
    /// Send Keys key of its own).
    private func menuButton(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@ AND NOT (identifier BEGINSWITH 'desktop.keyrow')", title)).firstMatch
    }

    private func isChecked(_ item: XCUIElement) -> Bool {
        item.exists && (item.isSelected || (item.value as? String) == "1")
    }

    private func toastBeginning(_ text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    }

    private func setMode(_ item: String, _ done: @escaping (String) -> Bool) {
        let status = app.staticTexts["desktop.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5), "desktop screen not open")
        guard !done(status.label) else { return }
        tapWhenReady(app.buttons["desktop.options"])
        tapWhenReady(menuButton(item))
        _ = poll(3) { done(status.label) }
    }

    private func setViewOnly() { setMode("View Only") { $0.hasSuffix("View Only") } }

    /// Control sends nothing by itself; the rows that use it touch only the toolbar, menus and the key row's Control key.
    private func setControl() { setMode("Control") { !$0.hasSuffix("View Only") } }

    /// Picks a Desktop Options item and reports whether its toast showed.
    private func pickMenuItem(_ item: String, toast: String) -> Bool {
        tapWhenReady(app.buttons["desktop.options"])
        tapWhenReady(menuButton(item))
        return poll(3) { self.app.staticTexts[toast].exists }
    }

    /// From the Macs list: taps the Desktop row and waits for Live (or Locked). Reports a fail for `row` otherwise.
    private func openDesktop(_ row: String) -> Bool {
        let entry = desktopRow()
        XCTAssertTrue(entry.waitForExistence(timeout: 20), "no Desktop row")
        entry.tap()  // the host list row, never the stage
        let status = app.staticTexts["desktop.status"]
        let live = poll(40) {
            self.closeUnlockSheet()
            return status.exists && (status.label.hasPrefix("Desktop · Live") || status.label.hasPrefix("Desktop · Locked"))
        }
        if !live {
            let detail = "desktop not Live within 40 s (\"\(status.exists ? status.label : "no status")\")"
            report(row, "fail", detail)
            XCTFail(detail)
        }
        return live
    }

    /// Show, Clipboard and Send Keys are disabled while the Mac is locked: those rows become device rows.
    private func skipIfLocked(_ row: String) -> Bool {
        XCTAssertTrue(app.staticTexts["desktop.status"].waitForExistence(timeout: 5), "desktop screen not open")
        guard isLocked() else { return false }
        report(row, "skip", "the Mac is locked; this row needs it unlocked (device row in plan 03-18)")
        return true
    }

    private func openShowList() {
        if device == "iPad" {
            tapWhenReady(app.buttons["desktop.show"])
        } else {
            tapWhenReady(app.buttons["desktop.options"])
            tapWhenReady(menuButton("Show..."))
        }
    }

    private func openClipboard() {
        if device == "iPad" {
            tapWhenReady(app.buttons["desktop.clipboard"])
        } else {
            tapWhenReady(app.buttons["desktop.options"])
            tapWhenReady(menuButton("Clipboard..."))
        }
    }

    /// Closes an open menu with a tap on the navigation bar between Back and the title: never the stage (below the bar)
    /// and never the menu (it opens under the trailing toolbar). A tap that went through would land on the bar.
    private func dismissMenu() {
        let bar = app.navigationBars.firstMatch.frame
        let back = app.navigationBars.buttons.element(boundBy: 0)
        let title = app.staticTexts["desktop.status"]
        let left = back.exists ? back.frame.maxX : bar.minX
        let right = title.exists ? min(title.frame.minX, bar.midX) : bar.midX
        let x = right > left ? (left + right) / 2 : left + 4
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: bar.midY)).tap()
    }

    /// Waits until the element's frame stops moving (keyboard and key row animations), so a tap lands on it.
    @discardableResult
    private func settled(_ element: XCUIElement) -> Bool {
        var last = element.frame
        return poll(5) {
            usleep(300_000)
            let now = element.frame
            defer { last = now }
            return element.exists && now == last
        }
    }

    private func randomWord() -> String {
        String(UInt64.random(in: 0...UInt64.max), radix: 36)
    }

    /// Saves a screenshot to PORTTY_UI_SHOTS. Desktop screenshots hold the Mac's name and screen: they are reviewed for
    /// secrets and then deleted, never committed.
    private func shot(_ name: String) {
        let url = URL(fileURLWithPath: env("PORTTY_UI_SHOTS")).appending(path: "\(name)-\(device).png")
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url)
    }

    /// One Mac-side request through scripts/desktop-ui-sim.sh (clip-* only); returns its answer.
    private func mac(_ command: String, timeout: TimeInterval = 20) -> String {
        Self.macRequest(command, timeout: timeout)
    }

    private static func macRequest(_ command: String, timeout: TimeInterval = 20) -> String {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PORTTY_UI_RPC"] ?? "")
        let id = String(format: "%.0f-%06d", Date().timeIntervalSince1970 * 1000, Int.random(in: 0..<1_000_000))
        do {
            try Data(command.utf8).write(to: dir.appending(path: "tmp.\(id)"))
            try FileManager.default.moveItem(at: dir.appending(path: "tmp.\(id)"), to: dir.appending(path: "req.\(id)"))
        } catch {
            XCTFail("cannot write a Mac request: \(error)")
            return ""
        }
        let response = dir.appending(path: "res.\(id)")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let data = try? Data(contentsOf: response) {
                try? FileManager.default.removeItem(at: response)
                return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            usleep(200_000)
        }
        XCTFail("no answer to the Mac request")
        return ""
    }
}
