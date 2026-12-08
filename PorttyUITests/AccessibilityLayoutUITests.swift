import UIKit
import XCTest

/// The end-of-phase visual checks from plans 02-10, 02-11, 02-12 and 02-15, at the largest accessibility text size,
/// against the app's fake Macs (`-uitest-scripted`, Debug builds; names under the reserved .example domain). No Mac
/// and no network beyond a failing DNS lookup. Run by `UI_NO_MAC=1 scripts/ui-sim.sh iphone|se
/// -only-testing:PorttyUITests/AccessibilityLayoutUITests`. Each check prints one `PORTTY-UI|device|row|result|detail`
/// line and saves screenshots to PORTTY_UI_SHOTS.
@MainActor
final class AccessibilityLayoutUITests: XCTestCase {
    let app = XCUIApplication()
    static let largest = "UICTContentSizeCategoryAccessibilityXXXL"
    static let typedMacs = ["studio.example", "mini.example", "build-server-in-the-back-office-with-a-long-name.example",
                            "laptop.example"]

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait  // a failed landscape row skips its defer and left the next rows rotated
    }

    // MARK: 02-10 host list

    func testHostListAtLargestSize() {
        launch()
        for name in Self.typedMacs { addTypedMac(name) }
        sleep(8)  // probes: the fake Macs answer at once, a .example lookup fails within the 5 s probe timeout
        pullToRefresh()
        let checkingOnPull = app.staticTexts["Checking..."].waitForExistence(timeout: 2)
        XCTAssertTrue(waitForNonExistence(app.staticTexts["Checking..."], timeout: 20), "still Checking... after pull")

        var problems: [String] = []
        var seen = Set<String>()
        // Page until a swipe no longer moves the list: a tall Can't reach explanation at this size can fill a page
        // with labels already seen, so "no new labels" stopped short of studio.
        for page in 0..<20 {
            shot("h10-hostlist-ax5-p\(page)")
            problems += layoutProblems(in: frontList(), page: "page \(page)")  // the iPad sidebar, not the detail
            let onScreen = app.staticTexts.allElementsBoundByIndex.filter(isOnScreen)
            seen.formUnion(onScreen.map(\.label))
            let before = onScreen.first.map { "\($0.label) \($0.frame)" }
            frontList().swipeUp(velocity: .slow)
            if app.staticTexts.allElementsBoundByIndex.first(where: isOnScreen).map({ "\($0.label) \($0.frame)" }) == before { break }
        }
        let states = ["Ready", "Nothing shared", "Can't reach"].filter { label in seen.contains(label) }
        let longName = seen.contains(Self.typedMacs[2])
        // The list ends at studio (Macs sort by name): swipe its session row for Remove Mac, then studio is gone.
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'shell,'")).firstMatch
        var removeShown = false
        if scrollTo(row) {
            // By frame: iOS 26 can give this on-screen row no hit point, so row.swipeLeft() would miss.
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)))
            removeShown = app.buttons["Remove Mac"].waitForExistence(timeout: 3)
            shot("h10-remove-mac-ax5")
            if removeShown {
                app.buttons["Remove Mac"].tap()
                removeShown = waitForNonExistence(row, timeout: 3)
            }
        }
        let ok = problems.isEmpty && states.count == 3 && longName && removeShown
        let detail = "states seen \(states); long name present \(longName); Checking... on pull \(checkingOnPull ? "seen" : "not seen (probe faster than the query)"); Remove Mac on swipe \(removeShown); layout problems: \(problems.isEmpty ? "none" : problems.joined(separator: "; "))"
        report("02-10", ok, detail)
        XCTAssertTrue(ok, detail)
    }

    // MARK: 02-11 key bar

    func testKeyBarAtLargestSize() {
        launch()
        addTypedMac("studio.example")
        // The long session name shows how the terminal title fits (the inline bar keeps it to one line).
        let session = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'claude-code-refactoring'")).firstMatch
        XCTAssertTrue(session.waitForExistence(timeout: 20), "session row missing")
        session.tap()
        let live = element(labelContains: "· Live").waitForExistence(timeout: 20)
        shot("h11-opened-ax5")
        if !live { print(app.debugDescription) }
        XCTAssertTrue(live, "session never went Live")
        let escape = app.buttons["keybar.escape"]
        if !escape.waitForExistence(timeout: 3) { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap() }
        XCTAssertTrue(escape.waitForExistence(timeout: 5), "key bar missing")
        sleep(1)
        shot("h11-keybar-ax5")

        let window = app.windows.firstMatch.frame
        let keys = ["escape", "tab", "ctrl", "opt", "shift", "left", "up", "down", "right", "pipe"].map { app.buttons["keybar.\($0)"] }
        let hide = app.buttons["keybar.hide"]
        var problems: [String] = []
        let firstFive = keys.prefix(5).allSatisfy { $0.isHittable && window.contains($0.frame) }
        if !firstFive { problems.append("first five keys not all visible") }
        if !(hide.isHittable && window.contains(hide.frame)) { problems.append("Hide Keyboard not visible") }
        let bar = escape.frame
        // Scroll the bar until each key is on screen and hittable, clear of Hide Keyboard.
        for key in keys {
            var tries = 0
            while !(key.isHittable && key.frame.maxX <= hide.frame.minX) && tries < 4 {
                app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: window.midX, dy: bar.midY))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .zero)
                        .withOffset(CGVector(dx: window.minX + 20, dy: bar.midY)))
                tries += 1
            }
            if !key.isHittable { problems.append("\(key.identifier) unreachable") }
            if key.frame.height < 44 || abs(key.frame.midY - bar.midY) > 1 { problems.append("\(key.identifier) frame \(key.frame)") }
        }
        shot("h11-keybar-scrolled-ax5")
        // Back to the start, then Ctrl armed until c is sent.
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.minX + 20, dy: bar.midY))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.maxX - 60, dy: bar.midY)))
        let ctrl = app.buttons["keybar.ctrl"]
        ctrl.tap()
        let armed = (ctrl.value as? String) == "armed"
        let armedFill = pixel(at: CGPoint(x: ctrl.frame.minX + 5, y: ctrl.frame.midY))
        let tinted = armedFill.b > armedFill.r + 0.25  // the blue accent, not white or the grey key fill
        shot("h11-ctrl-armed-ax5")
        app.typeText("c")
        sleep(1)
        let cleared = (ctrl.value as? String) != "armed"
        if !armed || !cleared || !tinted {
            problems.append(String(format: "Ctrl armed %@, tinted %@ (rgb %.2f %.2f %.2f), cleared after c %@",
                                   "\(armed)", "\(tinted)", armedFill.r, armedFill.g, armedFill.b, "\(cleared)"))
        }
        let title = element(labelContains: "claude-code-refactoring")
        let titleInBar = title.exists && window.contains(title.frame)
        if !titleInBar { problems.append("title outside the window") }
        shot("h11-title-ax5")
        let ok = problems.isEmpty
        let detail = "screen \(Int(window.width)) pt; first five keys visible \(firstFive); every key reachable by scrolling, Hide Keyboard pinned; Ctrl armed with the accent fill then cleared by c: \(armed && tinted && cleared); problems: \(ok ? "none" : problems.joined(separator: "; "))"
        report("02-11", ok, detail)
        XCTAssertTrue(ok, detail)
    }

    // MARK: 02-12 Settings

    func testSettingsAtLargestSize() {
        launch()
        var problems: [String] = []
        openSettings()
        XCTAssertTrue(app.staticTexts["Not connected"].waitForExistence(timeout: 5), "Not connected missing")
        let diagnostics = scrollTo(app.buttons["Diagnostics"])
        reopenSettings()
        problems += settingsPages("h12-settings-none-ax5")

        // API key: connect through Settings, read the detail line, open the Remove confirmation, keep it.
        connectFromSettings(kind: "Tailscale API key", fields: [("API key", true, "tskey-api-uitest-not-real")])
        let keyRow = app.staticTexts["API key"].waitForExistence(timeout: 10)
        let keyDetail = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Expires in'")).firstMatch.label
        problems += settingsPages("h12-settings-apikey-ax5")
        let keyPrompt = removePrompt(button: "Remove Key", title: "Remove Tailscale key?",
                                     message: "Portty forgets this key on this device. Macs found through Tailscale leave your list. Macs you typed in stay.",
                                     keep: "Keep Key", confirm: "Remove Key", shotName: "h12-remove-key-ax5")

        connectFromSettings(kind: "Tailscale OAuth client", fields: [("Client ID", false, "uitest-id-1234"), ("Client secret", true, "uitest-secret")])
        let clientRow = app.staticTexts["OAuth client"].waitForExistence(timeout: 10)
        let clientDetail = app.staticTexts["Client ID ending 1234"].exists
        problems += settingsPages("h12-settings-oauth-ax5")
        let clientPrompt = removePrompt(button: "Remove Client", title: "Remove Tailscale client?",
                                        message: "Portty forgets this client on this device. Macs found through Tailscale leave your list. Macs you typed in stay.",
                                        keep: "Keep Client", confirm: "Remove Client", shotName: "h12-remove-client-ax5")
        let backToNone = app.staticTexts["Not connected"].waitForExistence(timeout: 5)
        let ok = problems.isEmpty && diagnostics && keyRow && keyDetail.hasPrefix("Expires in") && keyPrompt && clientRow
            && clientDetail && clientPrompt && backToNone
        let detail = "none -> Not connected; API key -> \"\(keyDetail)\"; OAuth client -> Client ID ending 1234 \(clientDetail); Remove prompts with UI-SPEC copy: key \(keyPrompt), client \(clientPrompt); Diagnostics row \(diagnostics); layout problems: \(problems.isEmpty ? "none" : problems.joined(separator: "; "))"
        report("02-12", ok, detail)
        XCTAssertTrue(ok, detail)
    }

    // MARK: 02-15 Add Macs sheet walk

    func testAddMacsSheetWalk() {
        launch()
        app.openAddMacs()
        tapOption("Tailscale OAuth client")
        let connect = app.buttons["Connect Tailscale"]
        let disabledEmpty = scrollTo(connect) && !connect.isEnabled
        type("uitest-id-1234", into: field("Client ID"))
        let disabledHalf = !connect.isEnabled
        type("uitest-secret", into: field("Client secret", secure: true))
        let enabledFull = connect.isEnabled
        let secretDots = isDots(field("Client secret", secure: true).value, count: 13)
        shot("h15-oauth-dots")
        back()
        tapOption("Tailscale API key")
        type("tskey-api-uitest-not-real", into: field("API key", secure: true))
        let keyDots = isDots(field("API key", secure: true).value, count: 25)
        shot("h15-apikey-dots")
        back()
        tapOption("Tailscale OAuth client")
        let survived = (field("Client ID").value as? String) == "uitest-id-1234"
            && isDots(field("Client secret", secure: true).value, count: 13)
        back()
        tapOption("Type a Mac name")
        let name = app.textFields.firstMatch
        type("my mac", into: name)
        app.collectionViews.buttons["Add Mac"].tap()
        let spaceError = app.staticTexts["Use the full name, like my-mac.tailnet.ts.net."].waitForExistence(timeout: 3)
        shot("h15-typed-name-error")
        back()
        // Connect the API key (Tailscale is faked): the sheet closes and the 5-day key banner shows.
        tapOption("Tailscale API key")
        app.buttons["Connect Tailscale"].tap()
        dismissSavePassword()
        let banner = app.staticTexts["Tailscale key expires in 5 days"].waitForExistence(timeout: 10)
        shot("h15-key-banner")
        // With no Macs listed, the empty state sat over the banner and took the Replace Key tap (fixed in HostListView).
        let bannerProblems = layoutProblems(in: app.collectionViews.firstMatch, page: "banner")
        tapWhenReady(app.buttons["Replace Key"])
        let replaceForm = field("API key", secure: true).waitForExistence(timeout: 5)
        shot("h15-replace-key-form")
        app.buttons["Cancel"].tap()
        // Hand-off: + now offers "Tailscale connected, Manage in Settings", which closes the sheet and opens Settings.
        app.openAddMacs()
        tapOption("Tailscale connected")
        let settings = app.navigationBars["Settings"].waitForExistence(timeout: 5) && app.staticTexts["API key"].exists
        shot("h15-handoff-settings")
        let ok = disabledEmpty && disabledHalf && enabledFull && secretDots && keyDots && survived && spaceError && banner
            && bannerProblems.isEmpty && replaceForm && settings
        let detail = "Connect disabled empty \(disabledEmpty), with one field \(disabledHalf), enabled when full \(enabledFull); secrets as dots: client secret \(secretDots), API key \(keyDots); values survive switching \(survived); typed-name error copy \(spaceError); key banner \(banner), banner layout problems: \(bannerProblems.isEmpty ? "none" : bannerProblems.joined(separator: "; ")); Replace Key opens the API key form \(replaceForm); Manage in Settings hands off to Settings \(settings)"
        report("02-15", ok, detail)
        XCTAssertTrue(ok, detail)
    }

    // MARK: 03 desktop at the largest size in iPhone landscape

    /// The UI-SPEC long-text backstop and the key row's look, against a fake Mac that never streams: the Connecting card
    /// wraps a long Mac name, a toast wraps, and the key row above the keyboard is drawn (not a black band).
    func testDesktopAtLargestSizeLandscape() {
        launch()
        let name = "imac-in-the-kitchen-with-a-long-name-for-text-checks"
        addTypedMac("\(name).example")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let row = app.buttons["Desktop, \(name)"]
        XCTAssertTrue(row.waitForExistence(timeout: 20), "no Desktop row")
        XCTAssertTrue(scrollTo(row), "Desktop row not reachable")
        row.tap()
        let card = element(labelContains: "Connecting to ").waitForExistence(timeout: 10)
        sleep(1)  // the push and the rotation finish drawing
        shot("d17-connecting-ax-landscape")

        let toggle = app.buttons["desktop.keyboard"]
        let hide = app.buttons["desktop.keyrow.hide"]
        var keyRow = false
        if toggle.waitForExistence(timeout: 10) {
            toggle.tap()
            keyRow = hide.waitForExistence(timeout: 5)
            sleep(1)
            shot("d17-keyrow-ax-landscape")
        }

        // A long toast (Desktop Options > Touch), with the keyboard still up.
        app.buttons["desktop.options"].tap()
        let direct = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Direct Touch")).firstMatch
        // At this size the menu shows only its first section; the Touch items are further down.
        let viewOnly = app.buttons["View Only"]
        for _ in 0..<4 where viewOnly.waitForExistence(timeout: 2) && !(direct.exists && direct.isHittable) {
            viewOnly.swipeUp(velocity: .slow)
        }
        var toast = false
        if direct.waitForExistence(timeout: 5) {
            direct.tap()
            toast = element(labelContains: "Direct touch: tap where you want to click.").waitForExistence(timeout: 2)
            shot("d17-toast-ax-landscape")
        } else {
            print("menu buttons: \(app.buttons.allElementsBoundByIndex.map(\.label).joined(separator: ", "))")
        }
        // The row's own background, in the 4 pt above the pinned Hide key, never black. Sampled in portrait: the
        // screenshot's pixels do not follow the landscape coordinates.
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
        let rowFill = keyRow ? pixel(at: CGPoint(x: hide.frame.midX, y: hide.frame.minY - 2)) : (r: -1, g: -1, b: -1)
        let drawn = rowFill.r + rowFill.g + rowFill.b > 0.15
        let ok = card && keyRow && drawn && toast
        let detail = String(format: "Connecting card %@; key row %@, its background rgb %.2f %.2f %.2f (%@); toast %@; wrap reviewed by hand in the shots",
                            card ? "shown" : "not seen", keyRow ? "shown" : "missing", rowFill.r, rowFill.g, rowFill.b,
                            drawn ? "drawn" : "black", toast ? "shown" : "not shown")
        report("03-D17", ok, detail)
        XCTAssertTrue(ok, detail)
    }

    // MARK: Helpers

    private func launch(size: String = largest) {
        app.terminate()
        app.launchArguments = ["-uitest-reset", "-uitest-scripted", "-UIPreferredContentSizeCategoryName", size]
        app.launch()
        XCTAssertTrue(app.navigationBars["Macs"].waitForExistence(timeout: 10))
    }

    private func report(_ check: String, _ ok: Bool, _ detail: String) {
        print("PORTTY-UI|\(UIDevice.current.name)|\(check)|\(ok ? "pass" : "fail")|\(detail)")
    }

    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["PORTTY_UI_SHOTS"] else { return }
        let slug = UIDevice.current.name.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appending(path: "\(name)-\(slug).png"))
    }

    /// One screen point's colour, 0...1 per channel.
    private func pixel(at point: CGPoint) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let image = XCUIScreen.main.screenshot().image
        let scale = image.scale
        guard let cg = image.cgImage?.cropping(to: CGRect(x: point.x * scale, y: point.y * scale, width: 1, height: 1)) else {
            return (-1, -1, -1)
        }
        var rgba = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (CGFloat(rgba[0]) / 255, CGFloat(rgba[1]) / 255, CGFloat(rgba[2]) / 255)
    }

    private func isOnScreen(_ e: XCUIElement) -> Bool {
        let f = e.frame
        return !f.isEmpty && app.windows.firstMatch.frame.intersects(f) && f.minY >= navBottom()
    }

    private func navBottom() -> CGFloat { app.navigationBars.firstMatch.frame.maxY }

    /// The frontmost list: a sheet's list over the iPad sidebar (the tree order of the two is not stable), else the last.
    private func frontList() -> XCUIElement {
        let lists = app.collectionViews.allElementsBoundByIndex
        return lists.last { $0.identifier != "workspace.sidebar" } ?? lists.last ?? app.collectionViews.firstMatch
    }

    /// Hittable, or wholly inside the frontmost list (frontList()), below its own bar and
    /// above the keyboard: iOS 26 reports some on-screen list buttons as not hittable (hit point {-1, -1}), so frames
    /// decide, as in FirstRunUITests.
    private func reachable(_ e: XCUIElement) -> Bool {
        guard e.exists else { return false }
        if e.isHittable { return true }
        let list = frontList()
        var area = list.frame.intersection(app.windows.firstMatch.frame)
        let top = app.navigationBars.allElementsBoundByIndex.filter { $0.frame.intersects(list.frame) }.map(\.frame.maxY).max() ?? area.minY
        let keyboard = app.keyboards.firstMatch
        let bottom = keyboard.exists ? min(area.maxY, keyboard.frame.minY) : area.maxY
        area = CGRect(x: area.minX, y: max(area.minY, top), width: area.width, height: bottom - max(area.minY, top))
        return area.insetBy(dx: -1, dy: -1).contains(e.frame)
    }

    /// On-screen texts and buttons inside `container` (frames wholly inside the visible list, below the bar): each fits
    /// the window horizontally and no two overlap (pairs where one frame holds the other are a control and its own
    /// label). No isHittable check: iOS 26 reports bordered list buttons as not hittable though taps land
    /// (FirstRunUITests checks frames for the same reason); rows that need the tap make it.
    private func layoutProblems(in container: XCUIElement, page: String) -> [String] {
        let window = app.windows.firstMatch.frame
        let view = container.frame.intersection(window)
        let elements = (container.staticTexts.allElementsBoundByIndex + container.buttons.allElementsBoundByIndex)
            .filter { !$0.frame.isEmpty && view.contains($0.frame) && $0.frame.minY >= navBottom() }
        var problems: [String] = []
        for e in elements {
            if e.frame.minX < window.minX - 0.5 || e.frame.maxX > window.maxX + 0.5 { problems.append("\(page): '\(e.label)' off the edge") }
        }
        for (i, a) in elements.enumerated() {
            for b in elements[(i + 1)...] {
                let overlap = a.frame.intersection(b.frame)
                guard !overlap.isNull, overlap.width > 1, overlap.height > 1 else { continue }
                if a.frame.insetBy(dx: -1, dy: -1).contains(b.frame) || b.frame.insetBy(dx: -1, dy: -1).contains(a.frame) { continue }
                problems.append("\(page): '\(a.label)' overlaps '\(b.label)'")
            }
        }
        return problems
    }

    private func settingsPages(_ name: String) -> [String] {
        let list = frontList()  // the sheet's
        var problems: [String] = []
        sleep(1)  // let the pop back from a form settle; mid-animation rows read as not hittable
        for page in 0..<4 {
            shot("\(name)-p\(page)")
            problems += layoutProblems(in: list, page: "\(name) page \(page)")
            let before = list.cells.allElementsBoundByIndex.filter(isOnScreen).map(\.label)
            list.swipeUp(velocity: .slow)
            if list.cells.allElementsBoundByIndex.filter(isOnScreen).map(\.label) == before { break }
        }
        reopenSettings()  // back to the top; a swipe down at the top would dismiss the sheet
        return problems
    }

    /// Scrolls the frontmost list (frontList()) until `e` is reachable: up first, then back
    /// down in short drags, since a long swipe down at the top would dismiss the sheet. At accessibility sizes a
    /// list loads only the rows near the screen, so an off-screen row does not exist until scrolled to.
    private func scrollTo(_ e: XCUIElement) -> Bool {
        dismissSavePassword(wait: 0)
        let list = frontList()
        for _ in 0..<6 where !reachable(e) { list.swipeUp(velocity: .slow) }
        for _ in 0..<8 where !reachable(e) {
            let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 220)), withVelocity: .slow,
                        thenHoldForDuration: 0.2)
        }
        return reachable(e)
    }

    private func reopenSettings() {
        app.buttons["settings.close"].tap()
        XCTAssertTrue(app.navigationBars["Macs"].waitForExistence(timeout: 5))
        sleep(1)
        openSettings()
    }

    private func openSettings() {
        app.navigationBars["Macs"].buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }

    /// Settings' Connect Tailscale, then one credential option; the faked Tailscale accepts it and Settings returns.
    private func connectFromSettings(kind: String, fields: [(String, Bool, String)]) {
        tapWhenReady(app.buttons["Connect Tailscale"])
        tapOption(kind)
        for (title, secure, text) in fields { type(text, into: field(title, secure: secure)) }
        // Return submits the form (its onSubmit); Settings still holds its own Connect Tailscale row underneath.
        app.typeText("\n")
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), "Settings did not come back")
        dismissSavePassword()
    }

    private func removePrompt(button: String, title: String, message: String, keep: String, confirm: String, shotName: String) -> Bool {
        // The row and the dialog's confirm button share a label: the row is the first match.
        let row = app.buttons.matching(identifier: button).firstMatch
        tapWhenReady(row)
        let titleShown = app.staticTexts[title].waitForExistence(timeout: 5)
        let messageShown = app.staticTexts[message].exists
        shot(shotName)
        // At accessibility sizes iOS shows the dialog as a popover with no cancel button; tapping outside keeps.
        let keepButton = app.buttons[keep]
        let keepShown = keepButton.exists
        if keepShown { keepButton.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.3)).tap() }  // the popover fills all but the edge
        // Kept: the dialog goes and the credential row stays. Then remove it for real.
        let kept = waitForNonExistence(app.staticTexts[title], timeout: 3) && row.exists
        sleep(1)  // a tap during the popover's exit animation presents nothing
        tapWhenReady(row)
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 5))
        let confirmButton = app.buttons.matching(identifier: confirm).allElementsBoundByIndex.last { $0.isHittable && $0.frame != row.frame }
        confirmButton?.tap()
        print("PORTTY-UI-NOTE|\(button) dialog: title \(titleShown), message \(messageShown), kept \(kept), cancel button \(keepShown ? "shown" : "absent (popover, tap outside keeps)")")
        return titleShown && messageShown && kept
    }

    /// Back to the Add Macs options; on iPhone a tap while the keyboard animates can miss, so retry once.
    private func back() {
        let option = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Tailscale OAuth client'")).firstMatch  // the first option
        let button = app.buttons["BackButton"]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no Back button")
        button.tap()
        dismissSavePassword()
        if !option.waitForExistence(timeout: 3), button.exists { button.tap() }
        XCTAssertTrue(option.waitForExistence(timeout: 5), "Back did not return to the options")
    }

    /// Leaving a form with a secure field can bring up the system's Save Password? sheet (signed builds), sometimes
    /// late; keep it out. `wait: 0` only clears one already up.
    private func dismissSavePassword(wait: TimeInterval = 2) {
        let prompt = app.sheets["Save Password?"]
        if wait > 0 ? prompt.waitForExistence(timeout: wait) : prompt.exists { app.buttons["Not Now"].tap() }
    }

    private func tapOption(_ title: String) {
        tapWhenReady(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch, timeout: 2)
    }

    private func addTypedMac(_ name: String) {
        app.openAddMacs()
        tapOption("Type a Mac name")
        type(name, into: app.textFields.firstMatch)
        app.collectionViews.buttons["Add Mac"].tap()
        XCTAssertTrue(app.navigationBars["Macs"].waitForExistence(timeout: 5), "Add Mac did not return to the list")
    }

    private func field(_ title: String, secure: Bool = false) -> XCUIElement {
        (secure ? app.secureTextFields : app.textFields)
            .matching(NSPredicate(format: "label == %@ OR placeholderValue == %@", title, title)).firstMatch
    }

    private func type(_ text: String, into field: XCUIElement) {
        tapWhenReady(field)
        field.typeText(text)
    }

    private func isDots(_ value: Any?, count: Int) -> Bool {
        guard let value = value as? String else { return false }
        return value.count == count && value.allSatisfy { $0 == "•" }
    }

    private func element(labelContains text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func tapWhenReady(_ element: XCUIElement, timeout: TimeInterval = 10) {
        dismissSavePassword(wait: 0)
        _ = element.waitForExistence(timeout: timeout)
        if !reachable(element), !scrollTo(element) { print(app.debugDescription) }
        XCTAssertTrue(element.exists, "\(element) missing")
        // Reachable by frame only: tap the frame, since tap() aims at the missing hit point and lands nowhere.
        if element.isHittable { element.tap() } else { element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
    }

    private func waitForNonExistence(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !element.exists { return true }
            usleep(200_000)
        }
        return !element.exists
    }

    private func pullToRefresh() {
        let list = app.collectionViews.firstMatch
        let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
        start.press(forDuration: 0.1, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)),
                    withVelocity: .slow, thenHoldForDuration: 1.0)
    }
}
