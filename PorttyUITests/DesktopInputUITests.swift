import XCTest

/// Plans 04-09 to 04-12: desktop pointer and key rows, iPad. They run against the app's fake desktop Mac
/// (`-uitest-scripted`, a .example name that answers the hello with the control right and never streams) with DEBUG dry
/// input on (`-uitest-dry-input`): the page keeps every frame back from the Mac, stands in for the picture a fake Mac
/// never sends, and reports a name-free summary of each frame on `desktop.inputProbe`.
/// `UI_NO_MAC=1 scripts/ui-sim.sh ipad -only-testing:PorttyUITests/DesktopInputUITests`.
///
/// SAFETY (run rule 3): no row runs against the developer's Mac, and every row checks `desktop.inputProbe` exists (dry
/// input is on) before it touches the stage.
final class DesktopInputUITests: PorttyUITestCase {
    private static let mac = "imac-in-the-kitchen-with-a-long-name-for-text-checks"

    private var status: XCUIElement { app.staticTexts["desktop.status"].firstMatch }
    private var probe: XCUIElement { element("desktop.inputProbe") }
    private var stage: XCUIElement { element("desktop.stage") }

    /// The probe's summaries so far.
    private var frames: [String] {
        (probe.value as? String ?? "").split(separator: " ").map(String.init)
    }

    /// A stage point clear of the centred Connecting card.
    private func point(_ dx: CGFloat, _ dy: CGFloat) -> XCUICoordinate {
        stage.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: dy))
    }

    /// Reset launch with dry input, add the fake desktop Mac, open its Desktop row, and check dry input and Control.
    /// False (with a report line) if anything is missing, before the stage is touched.
    private func openDryDesktop(_ row: String) -> Bool {
        guard isPad else {
            report(row, "skip", "iPad row")
            return false
        }
        launch(reset: true, extra: ["-uitest-scripted", "-uitest-dry-input"])
        addTypedMac("\(Self.mac).example")
        let desktopRow = app.buttons["Desktop, \(Self.mac)"].firstMatch
        guard desktopRow.waitForExistence(timeout: 20) else { return fail(row, "no Desktop row for the fake Mac") }
        desktopRow.tap()
        guard status.waitForExistence(timeout: 10) else { return fail(row, "the desktop did not open") }
        guard probe.waitForExistence(timeout: 10) else { return fail(row, "dry input is off") }
        guard !status.label.hasSuffix("View Only") else { return fail(row, "not in Control: \(status.label)") }
        guard stage.waitForExistence(timeout: 5) else { return fail(row, "no stage") }
        return true
    }

    private func fail(_ row: String, _ detail: String) -> Bool {
        report(row, "fail", detail)
        XCTFail(detail)
        return false
    }

    /// Waits until the probe holds every summary in `want` (after `since` frames), up to `seconds`.
    private func waitForFrames(_ want: [String], since: Int = 0, seconds: TimeInterval = 5) -> [String] {
        let deadline = Date().addingTimeInterval(seconds)
        var got: [String] = []
        while Date() < deadline {
            got = Array(frames.dropFirst(since))
            if want.allSatisfy(got.contains) { break }
            usleep(200_000)
        }
        return got
    }

    /// The touch path's frames (rmove from the trackpad adapter) mean XCUITest delivered touches, not mouse events.
    private func viaTouch(_ got: [String]) -> Bool { got.contains("rmove") }

    private func judge(_ row: String, _ ok: Bool, _ got: [String], _ what: String) {
        let detail: String
        if ok {
            detail = "\(what); probe: \(got.suffix(12).joined(separator: " "))"
        } else if viaTouch(got) {
            detail = "XCUITest delivered touches, not mouse events (dry input dropped them); move \(what) to the device list"
        } else {
            detail = "\(what) not seen; probe: \(got.suffix(12).joined(separator: " "))"
        }
        report(row, ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    // MARK: P1 hover

    /// XCUITest's hover() gives the page no pointer event in the Simulator (probe run 2026-12-04), while its scroll
    /// gesture does give one located mouse pointermove (no wheel). So the row tries hover first and, if nothing comes,
    /// uses that pointermove as the hover: either way a pointerType mouse move with no button reaches the page's mouse
    /// encoder and the probe. Real hover stays a device row (plan 04-13).
    func testP1_HoverReachesMousePath() {
        guard openDryDesktop("P1") else { return }
        var before = frames.count
        point(0.2, 0.8).hover()
        point(0.3, 0.75).hover()
        var got = waitForFrames(["move"], since: before, seconds: 3)
        var how = "hover() reached the mouse path as move"
        if !got.contains("move") {
            before = frames.count
            point(0.3, 0.75).scroll(byDeltaX: 0, deltaY: -120)
            got = waitForFrames(["move"], since: before)
            how = "hover() gave no pointer event in the Simulator (device row); the scroll gesture's mouse pointermove reached the mouse path as move"
        }
        judge("P1", got.contains("move") && !viaTouch(got), got, how)
    }

    // MARK: P2 click and right click

    /// No context menu of any kind over the stage.
    private var menuShown: Bool { app.menus.count > 0 || app.menuItems.count > 0 }

    /// The right click is the native pointer layer's (a secondary-button tap recognizer) and runs in the Simulator. The
    /// Simulator's click() gives the page a mouse press with no location (clientX and clientY -1, aimed at <html>) and a
    /// touch tap (probe run 2026-12-04): the page rightly drops a press off the picture, so with no frame at all the left
    /// click half is a device row (plan 04-13). Any partial left-click frames fail the row.
    func testP2_ClickAndRightClick() throws {
        guard openDryDesktop("P2") else { return }
        var before = frames.count
        point(0.25, 0.8).click()
        let click = waitForFrames(["btn:0:d", "btn:0:u"], since: before, seconds: 3).filter { $0.hasPrefix("btn") }
        before = frames.count
        point(0.3, 0.8).rightClick()
        let right = waitForFrames(["btn:2:d", "btn:2:u"], since: before, seconds: 3)
        sleep(1)
        let menu = menuShown
        let rightOnce = Array(frames.dropFirst(before)).filter { $0.hasPrefix("btn") } == ["btn:2:d", "btn:2:u"]
        let clickOK = click == ["btn:0:d", "btn:0:u"]
        let clickDevice = click.isEmpty
        let ok = (clickOK || clickDevice) && rightOnce && !menu
        let clickText = clickOK ? "click btn 0 down and up" : clickDevice
            ? "click: the Simulator's press has no location, dropped by the page (device row)"
            : "click gave \(click.joined(separator: " "))"
        let detail = "\(clickText); right click \(rightOnce ? "btn 2 down and up once (native layer)" : "not once: \(right.joined(separator: " "))"); menu \(menu ? "shown" : "none")"
        report("P2", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    // MARK: P3 scroll and drag

    /// The Simulator's scroll gesture gives the page one mouse pointermove and no wheel, and its press-and-drag gives a
    /// location-less press and touch moves (probe run 2026-12-04). With neither a wheel nor any button frame the row is a
    /// device row (skipped, reported "device"); any partial frames (a press without its release) fail it.
    func testP3_ScrollAndDrag() throws {
        guard openDryDesktop("P3") else { return }
        var before = frames.count
        point(0.3, 0.75).scroll(byDeltaX: 0, deltaY: -120)
        let scroll = waitForFrames(["wheel"], since: before, seconds: 3)
        before = frames.count
        point(0.2, 0.8).click(forDuration: 0.3, thenDragTo: point(0.35, 0.7))
        let drag = waitForFrames(["btn:0:d", "move", "btn:0:u"], since: before, seconds: 3)
        let wheel = scroll.contains("wheel")
        let buttons = drag.filter { $0.hasPrefix("btn") }
        let down = drag.firstIndex(of: "btn:0:d"), up = drag.lastIndex(of: "btn:0:u")
        let dragOK = buttons == ["btn:0:d", "btn:0:u"] && down! < up! && drag[down!..<up!].contains("move")
        let detail = "scroll \(wheel ? "gave wheel" : "gave no wheel (\(scroll.joined(separator: " ")))"); drag \(dragOK ? "btn 0 down, move, btn 0 up" : "gave \(drag.isEmpty ? "nothing" : drag.joined(separator: " "))")"
        if !wheel && buttons.isEmpty {
            report("P3", "device", "XCUITest gives no wheel and no located press in the Simulator; \(detail)")
            throw XCTSkip("P3 is a device row: \(detail)")
        }
        let ok = wheel && dragOK
        report("P3", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    // MARK: K3 hardware keys without capture

    /// Plan 04-11: with the desktop shown in Control, the native capture responder holds the keyboard (no tap, no soft
    /// keyboard) and each hardware key reaches the page's Mac encoder as a down and an up (dry input: nothing is sent).
    /// The Simulator's typeKey cannot type Escape (plan 04-04 note), so Tab stands in when Escape gives nothing, and the
    /// Escape half is a device row (plan 04-13).
    func testK3_TypingWithoutCapture() {
        guard openDryDesktop("K3") else { return }
        var before = frames.count
        app.typeKey("a", modifierFlags: [])
        var letter = waitForFrames(["key:KeyA:d", "key:KeyA:u"], since: before, seconds: 3)
        if !letter.contains("key:KeyA:u") {
            // A key typed before the fake Mac's hello has put the page in Control is dropped there; the second counts.
            before = frames.count
            app.typeKey("a", modifierFlags: [])
            letter = waitForFrames(["key:KeyA:d", "key:KeyA:u"], since: before)
        }
        let letterOK = letter.filter { $0.hasPrefix("key:") } == ["key:KeyA:d", "key:KeyA:u"]
        before = frames.count
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        let escape = waitForFrames(["key:Escape:d", "key:Escape:u"], since: before, seconds: 3).filter { $0.hasPrefix("key:") }
        var named = "Escape"
        var namedOK = escape == ["key:Escape:d", "key:Escape:u"]
        if escape.isEmpty {
            named = "Tab (Escape gives nothing in the Simulator: device row)"
            before = frames.count
            app.typeKey(XCUIKeyboardKey.tab.rawValue, modifierFlags: [])
            let tab = waitForFrames(["key:Tab:d", "key:Tab:u"], since: before).filter { $0.hasPrefix("key:") }
            namedOK = tab == ["key:Tab:d", "key:Tab:u"]
        }
        let keyboard = app.keyboards.count > 0
        let ok = letterOK && namedOK && !keyboard
        let detail = "a \(letterOK ? "down and up" : "gave \(letter.joined(separator: " "))"); \(named) \(namedOK ? "down and up" : "missing"); soft keyboard \(keyboard ? "shown" : "none"); probe: \(frames.suffix(10).joined(separator: " "))"
        report("K3", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    // MARK: K4 to K6 key capture controls (plan 04-12)

    private var pill: XCUIElement { element("capture.pill").firstMatch }
    /// Desktop Options' Capture Keyboard item; SwiftUI drops `capture.toggle` inside a Menu, so it is found by label.
    private var captureItem: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Capture Keyboard")).firstMatch
    }
    private static let cmdHint = "Cmd shortcuts work in Portty here. Turn on Capture Keyboard in Desktop Options to send them to the Mac."
    private static let releasedNotice = "Keyboard released when this window lost focus."

    /// Types "a" until the page answers with a down and up: a key before the fake Mac's hello is dropped in View Only.
    private func keysReady() -> Bool {
        for _ in 0..<3 {
            let before = frames.count
            app.typeKey("a", modifierFlags: [])
            if waitForFrames(["key:KeyA:u"], since: before, seconds: 3).contains("key:KeyA:u") { return true }
        }
        return false
    }

    /// Desktop Options > Keyboard > Capture Keyboard; true when the pill shows.
    private func startCapture() -> Bool {
        tapWhenReady(app.buttons["desktop.options"].firstMatch)
        tapWhenReady(captureItem)
        return pill.waitForExistence(timeout: 5)
    }

    private func keyFrames(since: Int) -> [String] {
        Array(frames.dropFirst(since)).filter { $0.hasPrefix("key:") || $0 == "release" }
    }

    /// Capture from Desktop Options shows the pill; Cmd chords then go to the Mac (Cmd+1 too, which leaves the window's
    /// surface alone because Go is suspended); the release chord, and then a tap on the pill, give the keyboard back.
    /// XCUITest may not type Return in the Simulator (plan 04-04 note): if the chord gives nothing, the Desktop menu's
    /// Release Keyboard (the same chord as its key equivalent) stands in and the chord is a device row.
    func testK5_CaptureAndReleaseChord() {
        guard openDryDesktop("K5") else { return }
        guard keysReady() else { _ = fail("K5", "no key reached the probe: \(frames.suffix(10).joined(separator: " "))"); return }
        guard startCapture() else { _ = fail("K5", "Capture Keyboard showed no pill"); return }
        let keyboard = app.keyboards.count > 0
        var before = frames.count
        app.typeKey("k", modifierFlags: .command)
        let k = waitForFrames(["key:KeyK:d", "key:KeyK:u"], since: before)
        let kOK = k.contains("key:KeyK:d") && k.contains("key:KeyK:u")
        let statusBefore = status.label
        before = frames.count
        app.typeKey("1", modifierFlags: .command)
        let one = waitForFrames(["key:Digit1:d"], since: before)
        let oneOK = one.contains("key:Digit1:d") && status.exists && status.label == statusBefore && pill.exists

        before = frames.count
        var chord = "the chord"
        for key in [XCUIKeyboardKey.return.rawValue, "\n"] where pill.exists {
            app.typeKey(key, modifierFlags: [.control, .option, .command])
            _ = waitForNonExistence(pill, timeout: 2)
        }
        if pill.exists {
            chord = "Release Keyboard in the Desktop menu (XCUITest typed no Return: the chord is a device row)"
            let item = app.menuItems["Release Keyboard"].firstMatch
            if item.exists { item.tap() } else {
                chord = "Capture Keyboard in Desktop Options (no Return and no menu bar in the Simulator: the chord is a device row)"
                tapWhenReady(app.buttons["desktop.options"].firstMatch)
                tapWhenReady(captureItem)
            }
        }
        let chordGone = waitForNonExistence(pill, timeout: 3)
        let chordRelease = waitForFrames(["release"], since: before).contains("release")

        var tapOK = false
        if startCapture() {
            before = frames.count
            pill.tap()
            tapOK = waitForNonExistence(pill, timeout: 3) && waitForFrames(["release"], since: before).contains("release")
        }
        let ok = kOK && oneOK && chordGone && chordRelease && tapOK && !keyboard
        let detail = "pill shown; Cmd+K \(kOK ? "down and up" : "gave \(k.joined(separator: " "))"); Cmd+1 \(oneOK ? "forwarded, surface unchanged" : "gave \(one.joined(separator: " ")), status \(status.label)"); \(chord) \(chordGone && chordRelease ? "removed the pill and sent release" : "pill \(chordGone ? "gone" : "still shown"), release \(chordRelease)"); pill tap \(tapOK ? "released" : "did not release"); soft keyboard \(keyboard ? "shown" : "none")"
        report("K5", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// Without capture a Cmd chord with no app command stays in Portty: the hint toast shows and nothing reaches the Mac.
    func testK4_CmdChordWithoutCapture() {
        guard openDryDesktop("K4") else { return }
        guard keysReady() else { _ = fail("K4", "no key reached the probe"); return }
        let before = frames.count
        app.typeKey("k", modifierFlags: .command)
        let toast = app.staticTexts[Self.cmdHint].firstMatch.waitForExistence(timeout: 3)
        sleep(1)
        let sent = keyFrames(since: before).filter { $0.contains("KeyK") }
        let ok = toast && sent.isEmpty
        let detail = "Cmd+K: hint toast \(toast ? "shown" : "missing"); probe \(sent.isEmpty ? "gained no KeyK" : "gained \(sent.joined(separator: " "))")"
        report("K4", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// Capture ends when the app goes to the background; back in front there is no pill and the notice shows once.
    func testK6_CaptureReleasesOnBackground() {
        guard openDryDesktop("K6") else { return }
        guard keysReady() else { _ = fail("K6", "no key reached the probe"); return }
        guard startCapture() else { _ = fail("K6", "Capture Keyboard showed no pill"); return }
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        let notice = app.staticTexts[Self.releasedNotice].firstMatch.waitForExistence(timeout: 5)
        let noPill = !pill.exists
        let ok = notice && noPill
        let detail = "after Home and back: pill \(noPill ? "gone" : "still shown"); notice \(notice ? "shown" : "missing")"
        report("K6", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }
}
