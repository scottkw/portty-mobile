import UIKit
import XCTest

/// Plan 02-13's device checklist, the rows the Simulator can cover. Run only by scripts/ui-sim.sh, which supplies the
/// Mac's name at runtime and answers Mac-side requests (grid, share, unshare, file checks) between steps.
/// Each row prints one `PORTTY-UI|device|row|result|detail` line; the script collects them. Names are never printed.
/// Methods run in name order and share the app's state on purpose (cache, open session), like a person working
/// down the checklist.
@MainActor
final class DeviceChecklistUITests: XCTestCase {
    static let session = "portty-mobile-spike"
    let app = XCUIApplication()
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    /// These rows drive the real Mac; without the harness's Mac name (scripts/ui-sim.sh) they never run.
    override func setUpWithError() throws {
        try XCTSkipIf((ProcessInfo.processInfo.environment["PORTTY_UI_MAC"] ?? "").isEmpty, "real-Mac rows run only from scripts/ui-sim.sh")
    }

    override func setUp() {
        continueAfterFailure = false
        Self.skipQuiescence()
    }

    /// Once a terminal is open the app never reports "animations complete" (SwiftTerm keeps a timer-driven layer
    /// alive), so every XCUITest action waited 60 s. The tests wait for what they need explicitly instead.
    private static func skipQuiescence() {
        guard let cls = NSClassFromString("XCUIApplicationProcess") else { return }
        for name in ["shouldSkipPreEventQuiescence", "shouldSkipPostEventQuiescence"] {
            guard let method = class_getInstanceMethod(cls, NSSelectorFromString(name)) else { continue }
            let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
            method_setImplementation(method, imp_implementationWithBlock(yes))
        }
    }

    // MARK: Criterion 1 and Diagnostics

    func test01_DiagnosticsEmptyHostHint() {
        launch(reset: true)
        app.navigationBars["Macs"].buttons["Settings"].tap()
        // Settings grew in Phases 5 to 7: the Diagnostics link sits below the fold, so scroll to it first.
        for _ in 0..<8 where !app.buttons["Diagnostics"].exists { app.swipeUp() }
        tapWhenReady(app.buttons["Diagnostics"])
        let hint = app.staticTexts["Enter your Mac's MagicDNS name above to run the checks."]
        XCTAssertTrue(hint.waitForExistence(timeout: 5), "empty-host hint missing")
        let runAll = app.buttons["Run all"]
        XCTAssertTrue(runAll.exists, "Run all missing")
        XCTAssertFalse(runAll.isEnabled, "Run all enabled with an empty host field")
        report("1", "pass", "fresh state: hint shown, Run all disabled")
    }

    func test02_CredentialFormsRejectInvalidValues() {
        launch(reset: true)
        // A value that is not a key: Tailscale must refuse it and nothing may be saved.
        openAddOption("Tailscale API key")
        let key = field("API key", secure: true)
        tapWhenReady(key)
        key.typeText("portty-uitest-not-a-key")
        app.buttons["Connect Tailscale"].tap()
        let keyRefused = app.staticTexts["Tailscale didn't accept this key. Check that you copied all of it and that it hasn't expired."]
        let keyShown = keyRefused.waitForExistence(timeout: 20)
        let keyOther = keyShown ? "" : visibleErrorText()
        app.buttons["BackButton"].tap()  // back to the option list

        openAddOption("Tailscale OAuth client", fromSheet: true)
        let id = field("Client ID")
        tapWhenReady(id)
        id.typeText("portty-uitest-id")
        let secret = field("Client secret", secure: true)
        secret.tap()
        secret.typeText("portty-uitest-secret")
        app.buttons["Connect Tailscale"].tap()
        let clientRefused = app.staticTexts["Tailscale didn't accept this client. Check the ID and secret, and that it can read devices."]
        let clientShown = clientRefused.waitForExistence(timeout: 20)
        let clientOther = clientShown ? "" : visibleErrorText()
        app.buttons["BackButton"].tap()

        // Nothing saved: the option list still offers both credential kinds.
        let stillOffered = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Tailscale OAuth client'")).firstMatch.exists
            && app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Tailscale API key'")).firstMatch.exists
        app.buttons["addMacs.close"].tap()
        let detail = "invalid API key -> \(keyShown ? "refusal copy shown" : "got: \(keyOther)"); invalid OAuth client -> \(clientShown ? "refusal copy shown" : "got: \(clientOther)"); nothing saved: \(stillOffered ? "yes" : "no")"
        report("2-3", keyShown && clientShown && stillOffered ? "pass" : "fail", detail)
        XCTAssertTrue(keyShown && clientShown && stillOffered, detail)
    }

    func test03_TypedMacIsReady() {
        launch(reset: true)
        addTypedMac(env("PORTTY_UI_MAC"))
        let row = sessionRow()
        XCTAssertTrue(row.waitForExistence(timeout: 20), "session row missing after adding the Mac by name")
        XCTAssertTrue(app.staticTexts["Ready"].exists, "Mac not Ready")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Tailscale'")).firstMatch.exists)
        report("4", "pass", "typed name with no credential stored -> Ready")
        report("6", "pass", "Ready, lists \(Self.session)")
    }

    func test04_RelaunchShowsCacheThenRefreshes() {
        app.terminate()
        app.launchArguments = []
        app.launch()
        // First query after launch returns: the cached Mac must already be there (no network wait).
        let header = app.staticTexts[env("PORTTY_UI_MAC")]
        let atOnce = header.exists
        let sawChecking = app.staticTexts["Checking..."].exists
        let ready = sessionRow().waitForExistence(timeout: 20) && app.staticTexts["Ready"].exists
        pullToRefresh()
        let sawCheckingAfterPull = app.staticTexts["Checking..."].waitForExistence(timeout: 1)
        let readyAgain = app.staticTexts["Ready"].waitForExistence(timeout: 20)
        let detail = "cached Mac listed at the first query after relaunch: \(atOnce ? "yes" : "no"); Checking... seen: launch \(sawChecking ? "yes" : "no (probe faster than the UI query)"), pull \(sawCheckingAfterPull ? "yes" : "no (probe faster than the UI query)"); Ready after relaunch \(ready ? "yes" : "no"), after pull \(readyAgain ? "yes" : "no"); pull refresh changing the state is shown by row 8"
        let ok = atOnce && ready && readyAgain
        report("5", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    // MARK: Criterion 2

    func test05_NothingShared() {
        activate()
        XCTAssertTrue(mac("unshare").hasPrefix("ok"))
        sleep(2)
        pullToRefresh(shotName: "row8-during-pull")
        var nothing = app.staticTexts["Nothing shared"].waitForExistence(timeout: 10)
        if !nothing {
            pullToRefresh()
            nothing = app.staticTexts["Nothing shared"].waitForExistence(timeout: 10)
        }
        let shownState = settledState(excludingReady: false, timeout: 5)
        shot("row8-after-pulls")
        var coldLaunch = ""
        if !nothing {
            // Diagnostic: does a fresh process (cache shown, then its own probe) see the unshare?
            app.terminate()
            launch(reset: false)
            let cold = app.staticTexts["Nothing shared"].waitForExistence(timeout: 15)
            coldLaunch = "; relaunched while still unshared -> \(cold ? "Nothing shared" : "\"\(settledState(excludingReady: false, timeout: 5))\"")"
        }
        let explanation = app.staticTexts["Portty is running, but nothing is shared from this Mac. Share a session in Portty on the Mac, then pull down to refresh."].exists
        let hedged = app.staticTexts["Nothing shared, or Portty isn't running"].exists
        XCTAssertTrue(mac("share").hasPrefix("ok"))
        sleep(2)
        pullToRefresh()
        let back = sessionRow().waitForExistence(timeout: 20)
        shot("row8-after-share-pull")
        let ok = nothing && explanation && !hedged && back
        let detail = "unshare + pull -> \(nothing ? "Nothing shared" : "\"\(shownState)\"")\(explanation ? " with its explanation" : ", explanation missing")\(hedged ? ", hedged copy shown" : "")\(coldLaunch); share + pull -> \(back ? "Ready again" : "not Ready")"
        report("8", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func test06_NeverSeenPeer() {
        relaunchWithFreshProbe()
        addTypedMac(env("PORTTY_UI_PEER"))
        let state = settledState(excludingReady: true)
        let notRunning = app.staticTexts["Not running Portty"].exists
        let ok = state == "Nothing shared, or Portty isn't running" && !notRunning
        let detail = "online non-Mac peer (Linux, no Portty) typed by name -> \"\(state)\"\(notRunning ? " and Not running Portty" : ""); never Not running Portty: \(notRunning ? "no" : "yes")"
        report("9", ok ? "pass" : "fail (Simulator)", detail)
        removeTypedRow(for: state)
    }

    func test07_OfflineDevice() {
        relaunchWithFreshProbe()
        addTypedMac(env("PORTTY_UI_OFFLINE"))
        let started = Date()
        let state = settledState(excludingReady: true, timeout: 30)
        let took = Date().timeIntervalSince(started)
        let checkAgain = app.buttons["Check Mac Again"]
        var again = "not tried"
        if checkAgain.exists {
            checkAgain.tap()
            let checking = app.staticTexts["Checking..."].waitForExistence(timeout: 2)
            let back = settledState(excludingReady: true, timeout: 30)
            again = "Checking... \(checking ? "seen" : "not seen"), then \"\(back)\""
        }
        let ok = state == "Can't reach" && checkAgain.exists
        let detail = String(format: "offline tailnet device typed by name -> \"%@\" after %.1f s, Check Mac Again %@; tapped: %@",
                            state, took, checkAgain.exists ? "shown" : "missing", again)
        report("12", ok ? "pass" : "fail", detail)
        removeTypedRow(for: state)
        XCTAssertTrue(ok, detail)
    }

    // MARK: Criterion 3

    func test08_OpenRenderTitleAndPalette() {
        activate()
        openSession()
        let live = element(labelContains: "· Live")
        XCTAssertTrue(live.waitForExistence(timeout: 20), "title never showed Live")
        let titleOK = element(labelContains: Self.session).exists
        resetShell()
        typeInTerminal("printf '\\n\\e[31mred \\e[32mgreen \\e[33myellow \\e[34mblue \\e[35mmagenta \\e[36mcyan \\e[0m\\e[1mbold\\e[0m \\e[7mreverse\\e[0m\\n\\u250c\\u2500\\u2500\\u252c\\u2500\\u2500\\u2510\\n\\u2502ab\\u2502cd\\u2502\\n\\u2514\\u2500\\u2500\\u2534\\u2500\\u2500\\u2518\\n powerline:\\ue0b0\\ue0b2 folder:\\uf07c git:\\ue0a0\\n'\n")
        sleep(5)
        setAppearance("light")
        sleep(2)
        shot("row14-21-light")
        let light = terminalBackground()
        setAppearance("dark")
        sleep(2)
        shot("row14-21-dark")
        let dark = terminalBackground()
        typeInTerminal("vim -c 'syntax on' /etc/services\n")
        sleep(2)
        shot("row14-vim")
        typeInTerminal(":qa!\n")
        let paletteFollows = light.brightness > 0.6 && dark.brightness < 0.4
        report("21", titleOK && paletteFollows ? "pass" : "fail",
               String(format: "title shows the session name and \"{Mac} · Live\": %@; terminal background brightness light %.2f, dark %.2f; glyphs: see screenshots",
                      titleOK ? "yes" : "no", light.brightness, dark.brightness))
        report("14", "shots", "printf colour/box-drawing test and vim; judged from screenshots")
    }

    func test09_KeyBar() {
        activate()
        openSession()
        ensureKeyboard()
        typeInTerminal("cat > /tmp/pmkeys.bin\n")
        sleep(1)
        for key in ["escape", "tab"] { app.buttons["keybar.\(key)"].tap() }
        app.buttons["keybar.opt"].tap()
        typeInTerminal("x")
        app.buttons["keybar.shift"].tap()
        typeInTerminal("a")
        for key in ["up", "down", "right", "left", "pipe"] { app.buttons["keybar.\(key)"].tap() }
        typeInTerminal("\n")
        let ctrl = app.buttons["keybar.ctrl"]
        ctrl.tap()
        let armed = (ctrl.value as? String) == "armed"
        typeInTerminal("d")
        sleep(1)
        let cleared = (ctrl.value as? String) != "armed"
        let bytes = mac("keys")
        // Esc, Tab, Opt+x = ESC x, Shift+a = A, arrows (normal cursor mode), |, Return as LF through the tty.
        let expected = "1b091b78411b5b411b5b421b5b431b5b447c0a"
        let bytesOK = bytes == expected

        // Ctrl then c at the prompt: armed shown, then cleared.
        ctrl.tap()
        let armed2 = (ctrl.value as? String) == "armed"
        typeInTerminal("c")
        sleep(1)
        let cleared2 = (ctrl.value as? String) != "armed"

        // Hide Keyboard at the bar's trailing edge, then a tap on the terminal brings it back.
        app.buttons["keybar.hide"].tap()
        let hidden = waitForNonExistence(app.buttons["keybar.escape"], timeout: 5)
            && app.navigationBars.buttons["Show Keyboard"].exists
        sleep(1)
        tap(visible(0.5, 0.3))
        let back = app.buttons["keybar.escape"].waitForExistence(timeout: 5)
        let ok = bytesOK && armed && cleared && armed2 && cleared2 && hidden && back
        let detail = "bytes on the Mac \(bytesOK ? "match" : "differ: got \(bytes) want \(expected)") (Esc Tab Opt+x Shift+a arrows | Return); Ctrl armed/cleared: \(armed)/\(cleared), Ctrl+c armed/cleared: \(armed2)/\(cleared2); Hide Keyboard hides: \(hidden), tap brings back: \(back); pressed fill not observable by automation"
        report("15", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func test10_ScrollVimMouseAndTwoFingerPan() {
        activate()
        openSession()
        ensureKeyboard()
        typeInTerminal("clear; seq 1 2000\n")
        sleep(4)
        let term = terminal()
        // Two-finger pan: the view moves up/down and sideways (screens differ), and the Mac grid stays put. The
        // view starts at the grid's last rows (following the cursor), so up/down goes toward the top.
        let before = XCUIScreen.main.screenshot().pngRepresentation
        let vertical = twoFingerDrag(term, dx: 0, dy: 200)
        sleep(1)
        let afterVert = XCUIScreen.main.screenshot().pngRepresentation
        let sideways = twoFingerDrag(term, dx: -150, dy: 0)
        sleep(1)
        let afterSide = XCUIScreen.main.screenshot().pngRepresentation
        let pannedVert = vertical == nil && afterVert != before
        let pannedSide = sideways == nil && afterSide != afterVert
        _ = twoFingerDrag(term, dx: 150, dy: 0)
        let gridAfterPan = mac("grid")

        // One finger: drags down move the view to the grid's top, then into the scrollback (lines above the
        // 50-row grid). Jump to Bottom should then show; it is reported on its own.
        let jump = app.buttons["Jump to Bottom"]
        let beforeDrags = XCUIScreen.main.screenshot().pngRepresentation
        for _ in 0..<5 {
            _ = fingerDrag(from: visible(0.5, 0.15), to: visible(0.5, 0.9))
            sleep(1)
        }
        shot("row16-scrollback")
        let scrolled = XCUIScreen.main.screenshot().pngRepresentation != beforeDrags
        let jumpShown = jump.waitForExistence(timeout: 2)
        if jumpShown { jump.tap() }
        let jumped = jumpShown && waitForNonExistence(jump, timeout: 3)

        // vim with mouse=a: a one-finger drag scrolls vim (its top line moves), a tap shows the highlight circle.
        typeInTerminal("vim -c 'set mouse=a' /etc/services\n")
        sleep(2)
        _ = fingerDrag(from: visible(0.5, 0.9), to: visible(0.5, 0.2))
        sleep(1)
        tap(visible(0.3, 0.4))
        shot("row16-vim-tap")
        let vimSideBefore = XCUIScreen.main.screenshot().pngRepresentation
        let vimSide = twoFingerDrag(term, dx: -150, dy: 0)
        sleep(1)
        let vimSideAfter = XCUIScreen.main.screenshot().pngRepresentation
        typeInTerminal("\u{1b}:call writefile([line('w0')], '/tmp/pmvim.txt')\n")
        sleep(1)
        let topLine = Int(mac("vim")) ?? 0
        typeInTerminal(":qa!\n")
        let vimScrolled = topLine > 1
        let vimPanned = vimSide == nil && vimSideAfter != vimSideBefore
        let ok = scrolled && pannedSide && pannedVert && vimScrolled && vimPanned && gridAfterPan == "GRID 220x50"
        let detail = "five one-finger drags down moved the view into the scrollback: \(scrolled) (see screenshot); Jump to Bottom shown: \(jumpShown), tap returns: \(jumped); two-finger pan sideways: \(pannedSide)\(sideways.map { " (\($0))" } ?? ""), up/down: \(pannedVert); grid after pans: \(gridAfterPan); vim mouse=a one-finger drag moved the top line to \(topLine); two-finger sideways pan inside vim: \(vimPanned); tap circle: see screenshot"
        report("16", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func test11_SelectAndCopy() {
        activate()
        openSession()
        // Cursor following re-armed (keyboard hide and show) after the panning rows.
        ensureKeyboard()
        app.buttons["keybar.hide"].tap()
        sleep(1)
        tap(visible(0.5, 0.3))
        sleep(1)
        typeInTerminal("clear; for i in $(seq 20); do echo portty-copy-check-$i; done\n")
        sleep(5)
        shot("finding-after-clear")
        // The view keeps only the cursor row in sight, so after clear the new lines can sit above it: pan to the top.
        _ = twoFingerDrag(terminal(), dx: 0, dy: 600)
        sleep(1)
        _ = fingerDrag(from: visible(0.1, 0.15), to: visible(0.1, 0.15), hold: 1.2)  // row ~7 of the 20 text rows on both devices
        sleep(1)
        shot("row17-selection")
        var path = "long press"
        func copyItem() -> XCUIElement { app.menuItems["Copy"].exists ? app.menuItems["Copy"] : app.buttons["Copy"] }
        var menu = copyItem().waitForExistence(timeout: 3)
        if !menu, app.buttons["Select"].exists || app.menuItems["Select"].exists {
            (app.menuItems["Select"].exists ? app.menuItems["Select"] : app.buttons["Select"]).tap()
            path += " -> menu without Copy (Paste, Select, Select All) -> Select"
            sleep(1)
            menu = copyItem().waitForExistence(timeout: 3)
            shot("row17-selection-after-select")
        }
        path += menu ? " -> Copy shown" : " -> no Copy"
        let copy = copyItem()
        var toast = false
        if menu {
            copy.tap()
            toast = app.staticTexts["Copied"].waitForExistence(timeout: 2)
        }
        let copied = Int(mac("pbpaste")) ?? 0
        let ok = menu && toast && copied > 0
        let detail = "long press -> \(path); Copied toast: \(toast); clipboard holds \(copied) bytes; handles: see screenshot"
        report("17", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func test12_LongPaste() {
        activate()
        openSession()
        ensureKeyboard()
        // A. Text copied in another app (the Mac puts ~100 KB on the Simulator clipboard), pasted from the menu.
        let size = Int(mac("pbcopy")) ?? -1
        typeInTerminal("cat > /tmp/p.txt\n")
        sleep(2)
        let crossApp = pasteFromMenuAndCount()
        // B. The same ~100 KB copied inside Portty (Select All, Copy), then pasted from the menu: no cross-app prompt.
        let source = Int(mac("src")) ?? -1
        typeInTerminal("clear; cat /tmp/pmsrc.txt\n")
        sleep(6)
        _ = fingerDrag(from: visible(0.5, 0.5), to: visible(0.5, 0.5), hold: 1.2)
        sleep(1)
        var steps = "long press"
        for item in ["Select All", "Copy"] {
            func find() -> XCUIElement { app.menuItems[item].exists ? app.menuItems[item] : app.buttons[item] }
            if !find().waitForExistence(timeout: 3), item == "Copy" {
                // The menu closed after Select All: a long press on the selection brings it back.
                _ = fingerDrag(from: visible(0.5, 0.5), to: visible(0.5, 0.5), hold: 1.2)
                steps += " -> long press on the selection"
            }
            if find().waitForExistence(timeout: 3) {
                find().tap()
                steps += " -> \(item)"
                sleep(1)
            } else {
                steps += " -> no \(item)"
            }
        }
        let copiedToast = app.staticTexts["Copied"].waitForExistence(timeout: 2)
        steps += copiedToast ? " (Copied)" : ""
        let copied = Int(mac("pbpaste")) ?? -1
        typeInTerminal("cat > /tmp/p.txt\n")
        sleep(2)
        let sameApp = pasteFromMenuAndCount()
        let warning = app.staticTexts["Paste may be incomplete"].exists
        let crossOK = crossApp.received == size
        let sameOK = copied > 90_000 && sameApp.received == copied
        let detail = "A. text from another app: clipboard \(size) bytes, wc -c \(crossApp.received)\(crossApp.prompt ? " (Allow Paste prompt answered)" : " (no Allow Paste prompt appeared)"); B. copied in Portty (\(steps); source file \(source) bytes, clipboard \(copied) bytes incl. prompts), wc -c \(sameApp.received)\(warning ? "; Paste may be incomplete banner shown" : "")"
        report("18", crossOK && sameOK ? "pass" : (sameOK ? "fail (Simulator, cross-app only)" : "fail"), detail)
        XCTAssertTrue(crossOK && sameOK, detail)
    }

    /// Overflow-menu Paste into a waiting `cat > /tmp/p.txt`, wait until the file stops growing, Ctrl then d.
    private func pasteFromMenuAndCount() -> (received: Int, prompt: Bool) {
        app.navigationBars.buttons["Terminal Options"].tap()
        tapWhenReady(app.buttons["Paste"])
        let prompt = allowPasteIfAsked()
        var last = -1
        var stable = 0
        for _ in 0..<40 where stable < 2 {
            sleep(2)
            let now = Int(mac("wc")) ?? -1
            stable = now == last ? stable + 1 : 0
            last = now
        }
        app.buttons["keybar.ctrl"].tap()
        typeInTerminal("d")
        sleep(2)
        return (Int(mac("wc")) ?? -1, prompt)
    }

    func test13_Find() {
        activate()
        openSession()
        // The long paste before this row can still be echoing: let it finish, then start from a fresh prompt.
        sleep(5)
        resetShell()
        typeInTerminal("clear; seq 1 2000\n")
        sleep(8)
        shot("row19-before-find")
        app.navigationBars.buttons["Find in Scrollback"].tap()
        let field = field("Find in scrollback")
        tapWhenReady(field)
        field.typeText("199")
        let count = app.staticTexts["find.count"]
        XCTAssertTrue(count.waitForExistence(timeout: 3))
        let first = count.label
        shot("row19-find")
        field.typeText("\n")
        sleep(1)
        let second = count.label
        app.buttons["Close Find"].tap()
        let pattern = /^(\d+) of (\d+)$/
        let a = first.wholeMatch(of: pattern), b = second.wholeMatch(of: pattern)
        let ok = a != nil && b != nil && first != second && (Int(a!.2) ?? 0) >= 2
        let detail = "query 199 -> \"\(first)\", Return -> \"\(second)\" (seq 1 2000 prints 199 in 12 lines)"
        report("19", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    // MARK: Criterion 4

    func test14_RotationAndTwoFingerDragsKeepGrid() {
        activate()
        openSession()
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        let survivedLandscape = app.state == .runningForeground && terminal().exists
        let gridLandscape = mac("grid")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        var dragErrors: [String] = []
        for _ in 0..<3 {
            for (dx, dy) in [(-120.0, 0.0), (120.0, 0.0), (0.0, 150.0), (0.0, -150.0)] {
                if let error = twoFingerDrag(terminal(), dx: dx, dy: dy) { dragErrors.append(error) }
                usleep(300_000)
            }
        }
        if app.buttons["Jump to Bottom"].exists { app.buttons["Jump to Bottom"].tap() }
        let grid = mac("grid")
        let alive = app.state == .runningForeground && terminal().exists
        let ok = gridLandscape == "GRID 220x50" && grid == "GRID 220x50" && dragErrors.isEmpty
        let detail = "landscape: \(gridLandscape); back to portrait and 12 two-finger drags (both axes): \(grid)\(dragErrors.isEmpty ? "" : "; drag errors: \(Set(dragErrors))")"
        report("22", ok ? "pass" : "fail", detail)
        report("29", survivedLandscape && alive ? "pass" : "fail", "rotated to landscape and back; app still in the foreground with the session open: \(survivedLandscape && alive)")
        XCTAssertTrue(ok, detail)
    }

    func test15_PinchClaimsOnce() {
        activate()
        openSession()
        // Fingers 80 pt apart spread to 110 pt (scale about 1.4). Synthesized so the 1 s HUD is read right after lift.
        let center = visible(0.5, 0.5)
        let orientation = UIInterfaceOrientation(rawValue: XCUIDevice.shared.orientation.rawValue) ?? .portrait
        let record = XCSynthesizedEventRecord(name: "pinch out", interfaceOrientation: orientation)
        for side in [-1.0, 1.0] {
            let path = XCPointerEventPath(forTouchAt: CGPoint(x: center.x + 40 * side, y: center.y), offset: 0)
            path.move(to: CGPoint(x: center.x + 48 * side, y: center.y), atOffset: 0.2)
            path.move(to: CGPoint(x: center.x + 55 * side, y: center.y), atOffset: 0.5)
            path.liftUp(atOffset: 0.6)
            record.add(path)
        }
        // synthesize() returns only after the HUD is gone, so it runs off the main thread while the HUD is polled.
        nonisolated(unsafe) let pinch = record
        DispatchQueue.global().async { try? pinch.synthesize() }
        var hudPt: String?
        var hudGrid: String?
        let deadline = Date().addingTimeInterval(5)
        let gridToast = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", " × ")).firstMatch
        // One tree dump per poll: element queries retry for seconds once the 1 s toast has gone.
        var shotTaken = false
        while Date() < deadline, hudGrid == nil {
            if !shotTaken, gridToast.exists {
                shot("row23-hud")  // read by eye when the label itself is gone before the tree dump
                shotTaken = true
            }
            let tree = app.debugDescription
            if let m = tree.firstMatch(of: /label: '(\d+ pt)'/) { hudPt = String(m.1) }
            if let m = tree.firstMatch(of: /label: '(\d+ × \d+)'/) { hudGrid = String(m.1) }
        }
        sleep(1)
        let grid = mac("grid")
        let want = hudGrid.map { "GRID " + $0.replacingOccurrences(of: " × ", with: "x") }
        let ok = want != nil && grid == want
        let detail = "HUD \(hudPt ?? "pt not caught") then \(hudGrid ?? (shotTaken ? "cols × rows in screenshot row23-hud" : "no cols × rows caught")); grid command: \(grid)"
        report("23", ok ? "pass" : "fail", detail)
        // Back to the checklist grid and the default font for the rows that follow.
        _ = mac("claim 220 50")
        app.navigationBars.buttons["Terminal Options"].tap()
        tapWhenReady(app.buttons["Font Size"])
        tapWhenReady(app.buttons["Reset"])
        sleep(1)
        _ = mac("claim 220 50")
        XCTAssertTrue(ok, detail)
    }

    // MARK: Criterion 5 and Phase 1 rows

    func test16_BackgroundResume() {
        resumeCheck(row: "26", seconds: Int(env("PORTTY_UI_BG_SECS")) ?? 120, how: "in another app (Home)") {
            XCUIDevice.shared.press(.home)
        } wake: {}
        report("30", app.state == .runningForeground && terminal().exists ? "pass" : "fail",
               "Home Screen and back (covered by row 26's wait): app alive with the session open")
    }

    func test17_LockResume() {
        executionTimeAllowance = 1200  // the 10-minute lock plus setup and the scrollback checks
        let device = XCUIDevice.shared
        let lock = NSSelectorFromString("pressLockButton")
        guard device.responds(to: lock) else {
            report("24", "skip", "Simulator lock not available (pressLockButton missing)")
            return
        }
        resumeCheck(row: "24", seconds: Int(env("PORTTY_UI_LOCK_SECS")) ?? 600, how: "locked (Simulator lock button)") {
            device.perform(lock)
        } wake: {
            device.perform(lock)
            sleep(1)
            device.press(.home)
            sleep(1)
            device.press(.home)
        }
        report("31", app.state == .runningForeground && terminal().exists ? "pass" : "fail",
               "Simulator lock and unlock (covered by row 24's lock): app alive with the session open")
    }

    func test18_SharingTurnedOff() {
        activate()
        openSession()
        ensureKeyboard()
        app.buttons["keybar.ctrl"].tap()
        typeInTerminal("c")
        XCTAssertTrue(mac("unshare").hasPrefix("ok"))
        let shown = app.staticTexts["Sharing was turned off"].waitForExistence(timeout: 20)
        let backButton = app.buttons["Back to Macs"]
        var back = false
        if backButton.exists {
            backButton.tap()
            back = app.navigationBars["Macs"].waitForExistence(timeout: 5)
        }
        XCTAssertTrue(mac("share").hasPrefix("ok"))
        let ok = shown && back
        let detail = "unshare while open -> \"Sharing was turned off\": \(shown); Back to Macs returns to the list: \(back); shared again"
        report("27", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func test19_SessionEnded() throws {
        guard env("PORTTY_UI_KILL") == "1" else {
            report("28", "skip", "kill not allowed in this run")
            return
        }
        // A fresh process, so the session opens from the list rather than from the stored final state.
        app.terminate()
        app.launchArguments = []
        app.launch()
        pullToRefresh()
        openSession()
        XCTAssertTrue(element(labelContains: "· Live").waitForExistence(timeout: 20))
        typeInTerminal("clear; echo last-screen-marker\n")
        sleep(1)
        XCTAssertTrue(mac("kill").hasPrefix("ok"))
        let ended = app.staticTexts["Session ended"].waitForExistence(timeout: 20)
        let showLast = app.buttons["Show Last Screen"]
        var last = false
        if showLast.exists {
            showLast.tap()
            last = element(labelContains: "· Ended").waitForExistence(timeout: 5) && terminal().exists
            shot("row28-last-screen")
        }
        let ok = ended && last
        let detail = "kill while open -> \"Session ended\": \(ended); Show Last Screen shows the terminal with \"· Ended\": \(last)"
        report("28", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    // MARK: Resume check (rows 24 and 26)

    /// Runs a counter that prints `c<n>.` each second, leaves the app for `seconds`, comes back, and uses Find to
    /// check that every number around the break is in the scrollback exactly once (no gap, no repeat).
    private func resumeCheck(row: String, seconds: Int, how: String, leave: () -> Void, wake: () -> Void) {
        activate()
        openSession()
        let gridBefore = mac("claim 220 50")  // start from the checklist grid, so "grid after" measures the resume
        ensureKeyboard()
        typeInTerminal("clear; i=0; while true; do i=$((i+1)); echo \"c$i.\"; echo $i > /tmp/pmctr; sleep 1; done\n")
        sleep(4)
        let before = Int(mac("ctr")) ?? -1
        leave()
        sleep(2)
        shot("row\(row)-away")
        sleep(UInt32(max(0, seconds - 2)))
        wake()
        app.activate()
        let atOnce = terminal().waitForExistence(timeout: 2)
        shot("row\(row)-on-return")
        let reconnecting = app.staticTexts["Reconnecting..."].waitForExistence(timeout: 4)
        let live = element(labelContains: "· Live").waitForExistence(timeout: 30)
        sleep(4)
        let after = Int(mac("ctr")) ?? -1
        var checks: [String] = []
        var bad: [String] = []
        if before > 2, after > before + 4 {
            let targets = [before - 1, before, before + 1, before + 2, (before + after) / 2, after - 2]
            app.navigationBars.buttons["Find in Scrollback"].tap()
            let field = field("Find in scrollback")
            tapWhenReady(field)
            let count = app.staticTexts["find.count"]
            for n in targets {
                field.clear()
                field.typeText("c\(n).")
                usleep(500_000)
                let label = count.exists ? count.label : "none"
                checks.append("c\(n).=\(label)")
                if label != "1 of 1" { bad.append("c\(n). \(label)") }
            }
            app.buttons["Close Find"].tap()
        } else {
            bad.append("counter not readable (before \(before), after \(after))")
        }
        ensureKeyboard()
        app.buttons["keybar.ctrl"].tap()
        typeInTerminal("c")
        // Resuming must not change the Mac's grid either (criterion 4).
        let gridAfter = mac("grid")
        if gridAfter != "GRID 220x50" { bad.append("grid after resume \(gridAfter)") }
        let ok = atOnce && live && bad.isEmpty
        let detail = "\(how) \(seconds) s; counter \(before) when leaving, \(after) four seconds after Live; last screen at once: \(atOnce); Reconnecting... seen: \(reconnecting ? "yes" : "no (socket survived the suspension)"); Live again: \(live); scrollback: \(checks.joined(separator: ", ")); grid before: \(gridBefore), after: \(gridAfter)"
        report(row, ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    // MARK: Helpers

    private var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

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

    /// Attach to the running app, or start it with its cache (never a reset) if an earlier test failed and quit.
    private func activate() {
        if app.state == .notRunning {
            launch(reset: false)
        } else {
            app.activate()
        }
    }

    /// A Mac-side request answered by scripts/ui-sim.sh through files (the Simulator shares this Mac's file system).
    @discardableResult
    private func mac(_ command: String, timeout: TimeInterval = 120) -> String {
        let dir = URL(fileURLWithPath: env("PORTTY_UI_RPC"))
        let id = String(format: "%.0f-%06d", Date().timeIntervalSince1970 * 1000, Int.random(in: 0..<1_000_000))
        let request = dir.appending(path: "req.\(id)")
        let response = dir.appending(path: "res.\(id)")
        do {
            try Data(command.utf8).write(to: dir.appending(path: "tmp.\(id)"))
            try FileManager.default.moveItem(at: dir.appending(path: "tmp.\(id)"), to: request)
        } catch {
            XCTFail("cannot write a Mac request: \(error)")
            return ""
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let data = try? Data(contentsOf: response) {
                try? FileManager.default.removeItem(at: response)
                return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            usleep(200_000)
        }
        XCTFail("no answer to Mac request \(command.split(separator: " ").first ?? "")")
        return ""
    }

    /// SwiftUI text fields expose their title as the label or, with a prompt, only the placeholder.
    private func field(_ title: String, secure: Bool = false) -> XCUIElement {
        (secure ? app.secureTextFields : app.textFields)
            .matching(NSPredicate(format: "label == %@ OR placeholderValue == %@", title, title)).firstMatch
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

    private func waitForNonExistence(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !element.exists { return true }
            usleep(200_000)
        }
        return !element.exists
    }

    private func openAddOption(_ title: String, fromSheet: Bool = false) {
        if !fromSheet { app.openAddMacs() }
        tapWhenReady(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch)
    }

    private func addTypedMac(_ name: String) {
        XCTAssertFalse(name.isEmpty, "the script passed no name")
        openAddOption("Type a Mac name")
        let field = app.textFields.firstMatch
        tapWhenReady(field)
        field.typeText(name)
        app.collectionViews.buttons["Add Mac"].tap()
        XCTAssertTrue(app.navigationBars["Macs"].waitForExistence(timeout: 5))
    }

    private func visibleErrorText() -> String {
        app.staticTexts.allElementsBoundByIndex.map(\.label).first { $0.hasPrefix("Tailscale didn't") || $0.hasPrefix("Couldn't") } ?? "no message"
    }

    private static let states = ["Ready", "Nothing shared", "Nothing shared, or Portty isn't running", "Not running Portty",
                                 "Other account", "Tailscale off", "Can't reach"]

    /// The first non-Ready state once no Mac shows Checking... (the Ready row is this Mac).
    private func settledState(excludingReady: Bool, timeout: TimeInterval = 20) -> String {
        let deadline = Date().addingTimeInterval(timeout)
        sleep(1)
        while Date() < deadline {
            if !app.staticTexts["Checking..."].exists {
                let found = Self.states.filter { !(excludingReady && $0 == "Ready") && app.staticTexts[$0].exists }
                if let state = found.first { return state }
            }
            usleep(300_000)
        }
        return app.staticTexts["Checking..."].exists ? "still Checking..." : "no state"
    }

    private static let explanations = [
        "Can't reach": "The Mac didn't answer.",
        "Nothing shared, or Portty isn't running": "This Mac refused the connection.",
        "Not running Portty": "This device didn't answer like a Mac running Portty.",
        "Tailscale off": "This device isn't connected to Tailscale.",
    ]

    /// Typed rows are removed with a swipe on their explanation row, so the list is back to this Mac only.
    private func removeTypedRow(for state: String) {
        guard let prefix = Self.explanations[state] else { return }
        let text = NSPredicate(format: "label BEGINSWITH %@", prefix)
        let cell = app.collectionViews.cells.containing(text).firstMatch
        let row = cell.exists ? cell : app.staticTexts.matching(text).firstMatch
        guard row.exists else { return }
        row.swipeLeft()
        if !app.buttons["Remove Mac"].waitForExistence(timeout: 2) { row.swipeLeft(velocity: .slow) }
        tapWhenReady(app.buttons["Remove Mac"], timeout: 3)
    }

    private func sessionRow() -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", Self.session + ",")).firstMatch
    }

    private func terminal() -> XCUIElement {
        app.descendants(matching: .any)["\(Self.session) terminal"]
    }

    private func pullToRefresh(shotName: String? = nil) {
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        // Start on the first section (below the large title), drag well past the refresh threshold, hold, lift.
        // A press-and-drag, not a synthesized event record: on the iPad 27.2 Simulator the record drew the spinner
        // but never ran the refresh action (finding F4; the app logged no refresh for any such pull).
        let f = list.frame
        let from = CGPoint(x: f.midX, y: app.navigationBars["Macs"].frame.maxY + 60)
        let to = CGPoint(x: f.midX, y: min(f.maxY - 40, from.y + 450))
        let origin = app.coordinate(withNormalizedOffset: .zero)
        var start = origin.withOffset(CGVector(dx: from.x, dy: from.y))
        var end = origin.withOffset(CGVector(dx: to.x, dy: to.y))
        if UIDevice.current.userInterfaceIdiom == .pad {
            // The drag that ran the refresh on the iPad Simulator in the F4 check; from just below the nav bar it
            // drew the spinner without refreshing.
            start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
            end = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        }
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 1.0)
        if let shotName { shot(shotName) }
        sleep(1)
    }

    private func openSession() {
        if terminal().exists, app.staticTexts["Sharing was turned off"].exists == false {
            // Same session as the last row: close an edit menu or Find, then get a fresh prompt (a cat or counter
            // may still run). An open edit menu hides the toolbar buttons from queries.
            if app.buttons["Select All"].exists || app.menuItems["Select All"].exists { tap(visible(0.9, 0.95)) }
            if app.buttons["Close Find"].exists { app.buttons["Close Find"].tap() }
            resetShell()
            return
        }
        if !app.navigationBars["Macs"].exists, app.navigationBars.buttons.firstMatch.exists {
            app.buttons["BackButton"].tap()
        }
        if !sessionRow().waitForExistence(timeout: 20) { relaunchWithFreshProbe() }
        tapWhenReady(sessionRow(), timeout: 20)
        defer { resetShell() }
        // Querying while the keyboard is still coming up stalled XCUITest for about 300 s in the Simulator.
        sleep(4)
        XCTAssertTrue(terminal().waitForExistence(timeout: 20), "terminal missing")
        XCTAssertTrue(element(labelContains: "· Live").waitForExistence(timeout: 20), "session never went Live")
    }

    /// A fresh process probes on launch. Used where the list may still show a pull's stale state (finding F4: on
    /// the iPad Simulator a pull-to-refresh result was not applied), so the rows after row 8 start from the truth.
    private func relaunchWithFreshProbe() {
        app.terminate()
        launch(reset: false)
        _ = sessionRow().waitForExistence(timeout: 20)
    }

    private func ensureKeyboard() {
        if !app.buttons["keybar.escape"].exists { tap(visible(0.5, 0.3)) }
        XCTAssertTrue(app.buttons["keybar.escape"].waitForExistence(timeout: 5), "key bar missing")
    }

    /// Stops whatever an earlier run left in the session (a vim was found open): Esc, :qa!, Ctrl then c twice,
    /// then a clear screen. At a shell prompt ":qa!" is the no-op builtin.
    private func resetShell() {
        ensureKeyboard()
        app.buttons["keybar.escape"].tap()
        typeInTerminal(":qa!\n")
        sleep(1)
        for _ in 0..<2 {
            app.buttons["keybar.ctrl"].tap()
            typeInTerminal("c")
            sleep(1)
        }
        typeInTerminal("clear\n")
        sleep(1)
    }

    private func typeInTerminal(_ text: String) {
        app.typeText(text)
    }

    private func setAppearance(_ mode: String) {
        XCUIDevice.shared.appearance = mode == "dark" ? .dark : .light
        _ = mac("appearance \(mode)")  // the XCUIDevice setting alone did not take on the iPad
    }

    /// Average colour of a strip inside the terminal, below the toolbar.
    private func terminalBackground() -> (brightness: CGFloat, hex: String) {
        let image = XCUIScreen.main.screenshot().image
        let point = visible(0.92, 0.85)  // right edge of the visible terminal, clear of text and the keyboard
        let scale = image.scale
        let rect = CGRect(x: (point.x - 10) * scale, y: (point.y - 10) * scale, width: 20 * scale, height: 20 * scale)
        guard let cg = image.cgImage?.cropping(to: rect) else { return (-1, "none") }
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.interpolationQuality = .medium
        context?.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let brightness = (CGFloat(pixel[0]) + CGFloat(pixel[1]) + CGFloat(pixel[2])) / (3 * 255)
        return (brightness, String(format: "#%02x%02x%02x", pixel[0], pixel[1], pixel[2]))
    }

    /// Screenshots go to the script's folder under build/ (gitignored); only reviewed, name-free ones are committed.
    private func shot(_ name: String) {
        let url = URL(fileURLWithPath: env("PORTTY_UI_SHOTS")).appending(path: "\(name)-\(device).png")
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url)
    }

    @discardableResult
    private func allowPasteIfAsked() -> Bool {
        for source in [springboard, app] {
            let allow = source.buttons["Allow Paste"]
            if allow.waitForExistence(timeout: 3) {
                allow.tap()
                return true
            }
        }
        return false
    }

    /// A point in the part of the terminal on screen: below the navigation bar, above the key bar (or the screen
    /// bottom when the keyboard is hidden).
    private func visible(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        let frame = terminal().frame
        let top = app.navigationBars.firstMatch.frame.maxY
        let keyBar = app.buttons["keybar.escape"]
        let bottom = keyBar.exists ? keyBar.frame.minY - 4 : frame.maxY - 40
        return CGPoint(x: frame.minX + frame.width * x, y: top + (bottom - top) * y)
    }

    private func tap(_ point: CGPoint) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
    }

    /// One finger, 0.6 s: XCUITest's own press-and-drag did not register as a pan in the terminal.
    /// `hold` > 0 keeps the finger still that long first (a long press when from == to).
    private func fingerDrag(from: CGPoint, to: CGPoint, hold: Double = 0) -> String? {
        let orientation = UIInterfaceOrientation(rawValue: XCUIDevice.shared.orientation.rawValue) ?? .portrait
        let record = XCSynthesizedEventRecord(name: "one-finger drag", interfaceOrientation: orientation)
        let path = XCPointerEventPath(forTouchAt: from, offset: 0)
        if hold > 0 { path.move(to: from, atOffset: hold) }
        path.move(to: CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), atOffset: hold + 0.3)
        path.move(to: to, atOffset: hold + 0.6)
        path.liftUp(atOffset: hold + 0.7)
        record.add(path)
        do {
            try record.synthesize()
            return nil
        } catch {
            return "synthesis failed: \((error as NSError).code)"
        }
    }

    /// Two fingers 60 pt apart dragged together by (dx, dy) over 0.5 s. Returns an error description, nil on success.
    private func twoFingerDrag(_ element: XCUIElement, dx: CGFloat, dy: CGFloat) -> String? {
        let center = visible(0.5, 0.5)
        let orientation = UIInterfaceOrientation(rawValue: XCUIDevice.shared.orientation.rawValue) ?? .portrait
        let record = XCSynthesizedEventRecord(name: "two-finger pan", interfaceOrientation: orientation)
        for offset in [-30.0, 30.0] {
            let start = CGPoint(x: center.x + offset, y: center.y)
            let path = XCPointerEventPath(forTouchAt: start, offset: 0)
            path.move(to: CGPoint(x: start.x + dx / 2, y: start.y + dy / 2), atOffset: 0.25)
            path.move(to: CGPoint(x: start.x + dx, y: start.y + dy), atOffset: 0.5)
            path.liftUp(atOffset: 0.6)
            record.add(path)
        }
        do {
            try record.synthesize()
            return nil
        } catch {
            return "synthesis failed: \((error as NSError).code)"
        }
    }
}

private extension XCUIElement {
    func clear() {
        guard let value = value as? String, !value.isEmpty, value != placeholderValue else { return }
        tap()
        typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
    }
}
