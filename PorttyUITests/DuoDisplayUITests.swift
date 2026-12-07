import XCTest

/// Phase 6 plan 06-04 (DUO-03, DUO-04): flat open is the iPad layout, the outer display and narrow windows are the
/// compact stack, folding mid-session keeps the session, window affordances follow the scene's capability. X1 and X2
/// run on the iPad and iPhone; X3-X7 on the iPhone Duo (X4-X6 need a pose: UI_POSE_SECS; X6 needs the real Mac).
final class DuoDisplayUITests: DuoUITestCase {
    private static let refusalToast = "Couldn't open a new window. Close a window, then try again."
    private var sidebar: XCUIElement { element("workspace.sidebar").firstMatch }
    private var window: CGRect { app.windows.firstMatch.frame }

    /// X1 (iPad): a synthetic inactive fold keeps exactly the Phase 4 sidebar and detail, with no dead band.
    func testX1_FlatOpenIsIPadLayout() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        launchDemo(["-uitest-fold", "inactive"])
        finish("X1", flatProblems(row: "x1"))
    }

    /// X2 (iPhone): the Phase 2 compact stack; the scripted (non-demo) row offers no new window on iPhone.
    func testX2_CompactStackOnIPhone() throws {
        guard !isPad, !isDuo else { throw XCTSkip("iPhone only") }
        launchDemo()
        var problems: [String] = []
        if sidebar.exists { problems.append("sidebar on iPhone") }
        if !app.navigationBars["Macs"].waitForExistence(timeout: 10) { problems.append("no Macs bar") }
        tapWhenReady(sessionRow("shell"), timeout: 20)
        let terminal = terminal("shell").firstMatch
        if !terminal.waitForExistence(timeout: 20) { problems.append("terminal missing") }
        let term = terminal.frame, win = window
        if abs(term.width - win.width) > 1 { problems.append("terminal width \(term.width) vs window \(win.width)") }
        let back = backButton
        if !(back.exists && back.label == "Macs") { problems.append("back reads '\(back.exists ? back.label : "-")'") }
        shot("duo-x2-compact-stack")
        let offered = newWindowOffered()
        if offered { problems.append("Open in New Window offered on iPhone") }
        detail = "terminal=\(term) window=\(win) back=\(back.exists ? back.label : "-") newWindow=\(offered ? "offered" : "none")"
        finish("X2", problems)
    }

    /// X3 (Duo, default pose): the layout follows the readout; a new-window request ends in a window or the Phase 4
    /// toast, never an alert.
    func testX3_DuoDefaultPose() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        launchDemo()
        var problems: [String] = []
        // Regions arrive a few passes after launch (D01).
        guard let readout = readout(timeout: 10, until: { $0.division != "none" || $0.occlusions >= 1 }) ?? readout()
        else { return finish("X3", ["no readout"]) }
        problems += layoutMatches(readout)
        let before = windowCount
        var outcome = "not offered"
        if newWindowOffered(keepMenu: true) {
            app.buttons["Open in New Window"].firstMatch.tap()
            let toast = element("toast.text").firstMatch
            let deadline = Date().addingTimeInterval(8)
            while Date() < deadline {
                if app.alerts.count > 0 { break }
                if toast.exists || windowCount > before { break }
                usleep(250_000)
            }
            if app.alerts.count > 0 {
                problems.append("alert shown")
                outcome = "alert"
            } else if toast.exists {
                if toast.label != Self.refusalToast { problems.append("toast '\(toast.label)'") }
                outcome = "refused with toast"
            } else if windowCount > before {
                outcome = "new window"
            } else {
                problems.append("neither a window nor the toast")
                outcome = "nothing"
            }
        }
        shot("duo-x3-default")
        detail = "\(readout.raw) newWindow=\(outcome)"
        finish("X3", problems)
    }

    /// X4 (Duo, closed): the outer display is the compact stack; titles on vertical bars; key bar clear of cameras.
    func testX4_DuoOuterDisplay() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        launchDemo()
        let readout = try requirePose("closed") { $0.horizontal == "compact" && $0.division == "none" }
        var problems: [String] = []
        if sidebar.exists { problems.append("sidebar on the outer display") }
        tapRevealing(sessionRow("shell"))
        if !element(labelContains: "· Live").waitForExistence(timeout: 20) { problems.append("never Live") }
        showKeyboard()
        let bars = self.readout(timeout: 2) { _ in true } ?? readout
        if bars.verticalBars {
            let bar = app.navigationBars.firstMatch
            if !bar.staticTexts["shell"].exists { problems.append("no title 'shell' on vertical bars") }
            if !bar.staticTexts["demo-studio · Live"].exists { problems.append("no subtitle 'demo-studio · Live'") }
        }
        problems += occlusionProblems()
        shot("duo-x4-outer")
        detail = bars.raw
        finish("X4", problems)
    }

    /// X5 (Duo, flat open): the X1 assertions on the real inactive fold.
    func testX5_DuoFlatOpen() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        launchDemo()
        try requirePose("open") { $0.division == "inactive" && $0.horizontal == "regular" }
        finish("X5", flatProblems(row: "x5"))
    }

    /// X6 (Duo, real Mac, default ui-sim.sh mode): closing and opening mid-session keeps the session Live, the
    /// keyboard up and the grid unclaimed. Types nothing into the session.
    func testX6_DuoFoldMidSessionKeepsSession() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        let macName = env("PORTTY_UI_MAC")
        // UI_NO_MAC=1 passes a reserved .invalid name.
        guard !macName.isEmpty, !macName.hasSuffix(".invalid") else { throw XCTSkip("needs the real Mac (PORTTY_UI_MAC)") }
        app.launchArguments = ["-uitest-reset"]
        app.launch()
        addMac(macName, session: "portty-mobile-spike")
        tapWhenReady(sessionRow("portty-mobile-spike"), timeout: 30)
        var problems: [String] = []
        if !element(labelContains: "· Live").waitForExistence(timeout: 30) { problems.append("never Live") }
        showKeyboard()
        var notes: [String] = []
        for (pose, until) in [("closed", { (r: DuoReadout) in r.horizontal == "compact" && r.division == "none" }),
                              ("open", { (r: DuoReadout) in r.horizontal == "regular" && r.division == "inactive" })] {
            let sawReconnecting = try requirePoseWatching(pose, until: until)
            sleep(2)
            if sawReconnecting { problems.append("Reconnecting... after \(pose)") }
            if !element(labelContains: "· Live").exists { problems.append("not Live after \(pose)") }
            if !keyboardUp { problems.append("keyboard lost after \(pose)") }
            let grid = mac("grid")
            if grid != "GRID 220x50" { problems.append("\(pose): \(grid)") }
            notes.append("\(pose): \(grid)")
        }
        shot("duo-x6-fold-mid-session")
        detail = notes.joined(separator: "; ")
        finish("X6", problems)
    }

    /// X7 (Duo, synthetic half-width window): the compact stack in the half, nothing touching the fold or cameras,
    /// key bar keys at their full-width size and scrolling instead of shrinking.
    func testX7_DuoSplitHalfCompact() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        let label = "synthetic half-width window (emulates iPhone Split View, not real Split View)"
        launchDemo()
        try requirePose("open") { $0.division != "none" && $0.horizontal == "regular" }
        tapWhenReady(sessionRow("shell"), timeout: 20)
        _ = element(labelContains: "· Live").waitForExistence(timeout: 20)
        showKeyboard()
        guard element("keybar.esc").waitForExistence(timeout: 5) else {
            reportDuo("X7", "skip", "\(label); no software keyboard (Hardware Keyboard Simulation on)")
            throw XCTSkip("no software keyboard (Hardware Keyboard Simulation on)")
        }
        let fullWidths = keyWidths()
        app.terminate()

        launchDemo(["-uitest-split-half"])
        var problems: [String] = []
        let readout = self.readout(timeout: 10) { $0.horizontal == "compact" }
        if readout == nil { problems.append("readout never h=compact") }
        let mode = arrangementMode()
        if mode != "standard" { problems.append("arrangement \(mode)") }
        if sidebar.exists { problems.append("sidebar in the half") }
        if !app.navigationBars["Macs"].waitForExistence(timeout: 10) { problems.append("no Macs bar") }
        tapWhenReady(sessionRow("shell"), timeout: 20)
        let terminal = terminal("shell").firstMatch
        if !terminal.waitForExistence(timeout: 20) { problems.append("terminal missing") }
        let term = terminal.frame, win = window
        if term.width > win.width / 2 + 1 && term.height > win.height / 2 + 1 {
            problems.append("terminal \(term) outside the half of \(win)")
        }
        showKeyboard()
        guard element("keybar.esc").waitForExistence(timeout: 5) else {
            reportDuo("X7", "skip", "\(label); no software keyboard (Hardware Keyboard Simulation on)")
            throw XCTSkip("no software keyboard (Hardware Keyboard Simulation on)")
        }
        let keepOut = (foldFrame().map { [$0] } ?? []) + occlusionFrames()
        for frame in keepOut {
            if !apart(element("keybar.esc").frame, frame) { problems.append("keybar.esc touches \(frame)") }
            if !apart(term, frame) { problems.append("terminal touches \(frame)") }
        }
        let halfWidths = keyWidths()
        for (id, width) in fullWidths {
            guard let now = halfWidths[id] else { continue }
            if abs(now - width) > 1 { problems.append("\(id) \(width) -> \(now)") }
        }
        var scroll = "keys fit the bar"
        if let last = keys.last, element("keybar.hide").exists {
            let barEnd = element("keybar.hide").frame.minX
            if last.frame.minX >= barEnd {
                element("keybar.esc").swipeLeft()
                sleep(1)
                if last.frame.maxX <= barEnd + 4 { scroll = "keys scroll" } else {
                    problems.append("last key \(last.frame) never scrolled into the bar (ends \(barEnd))")
                }
            }
        }
        shot("duo-x7-split-half")
        detail = "\(label); \(readout?.raw ?? "-") terminal=\(term) window=\(win) keys=\(halfWidths.count) \(scroll)"
        finish("X7", problems)
    }

    // MARK: Helpers

    private var detail = ""

    private var backButton: XCUIElement {
        let back = app.navigationBars.buttons["BackButton"]
        return back.exists ? back : app.navigationBars.buttons.element(boundBy: 0)
    }

    private var keys: [XCUIElement] {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'keybar.' AND identifier != 'keybar.hide'"))
            .allElementsBoundByIndex.sorted { $0.frame.minX < $1.frame.minX }
    }

    private func keyWidths() -> [String: CGFloat] {
        Dictionary(keys.map { ($0.identifier, $0.frame.width) }, uniquingKeysWith: { first, _ in first })
    }

    private var keyboardUp: Bool { app.keyboards.firstMatch.exists || element("keybar.esc").exists }

    private func showKeyboard() {
        if keyboardUp { return }
        let show = app.buttons["Show Keyboard"].firstMatch
        if show.waitForExistence(timeout: 5) { show.tap() }
        _ = app.keyboards.firstMatch.waitForExistence(timeout: 5)
    }

    /// Touch and hold the scripted (non-demo) "shell" row: demo rows never offer a new window (HostSectionView).
    private func newWindowOffered(keepMenu: Bool = false) -> Bool {
        app.terminate()
        app.launchArguments = ["-uitest-reset", "-uitest-scripted"]
        app.launch()
        addMac("studio.example", session: "shell")
        let row = sessionRow("shell")
        guard row.waitForExistence(timeout: 20) else { return false }
        row.press(forDuration: 1.2)
        let item = app.buttons["Open in New Window"].firstMatch
        let offered = item.waitForExistence(timeout: 3)
        if offered && !keepMenu { app.tap() }
        return offered
    }

    /// addTypedMac for the Duo: its outer display draws bars vertically (the + is not in the Macs bar), and in every
    /// pose the keyboard can hide the sheet's Add Mac button, so the field's own submit adds it.
    private func addMac(_ name: String, session: String) {
        let menu = app.buttons["Add"].firstMatch, plain = app.buttons["Add Mac"].firstMatch
        let deadline = Date().addingTimeInterval(10)
        while !menu.exists && !plain.exists && Date() < deadline { usleep(200_000) }
        if menu.exists {
            // The checklist has its own "Add a Mac": the menu's item is the one nearest the +.
            let near = menu.frame, items = app.buttons.matching(identifier: "Add a Mac"), before = items.count
            menu.tap()
            let opened = Date().addingTimeInterval(5)
            while items.count <= before && Date() < opened { usleep(200_000) }
            let distance = { (e: XCUIElement) in hypot(e.frame.midX - near.midX, e.frame.midY - near.midY) }
            items.allElementsBoundByIndex.min { distance($0) < distance($1) }?.tap()
        } else {
            tapWhenReady(plain)
        }
        tapWhenReady(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Type a Mac name")).firstMatch)
        let field = app.textFields.firstMatch
        tapWhenReady(field)
        // Return runs the same add as the sheet's Add Mac button. That button can sit under the soft keyboard (open
        // pose: 472 vs keyboard top 442) while XCUITest still calls it hittable, so a tap lands on the keyboard.
        field.typeText(name + "\n")
        let listed = sessionRow(session).waitForExistence(timeout: 30)
        if !listed { print(app.debugDescription) }  // the script redacts names from the log
        XCTAssertTrue(listed, "\(session) never listed")
    }

    /// The closed-turned outer display (678x466) lists "shell" below the visible rows, and a list row off screen is
    /// not in the tree yet, so scroll until it is.
    private func tapRevealing(_ row: XCUIElement, timeout: TimeInterval = 20) {
        let list = app.collectionViews.firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        // Let the demo Macs load first, so a swipe never scrolls past a row that was about to appear.
        _ = row.waitForExistence(timeout: 5)
        while !row.exists && Date() < deadline {
            if list.exists { list.swipeUp(velocity: .slow) } else { usleep(500_000) }
        }
        tapWhenReady(row)
    }

    /// regular means the sidebar, compact means the stack (the laptop pose may collapse the sidebar, U-11).
    private func layoutMatches(_ readout: DuoReadout) -> [String] {
        if readout.horizontal == "regular" {
            let toggle = app.buttons.matching(NSPredicate(
                format: "identifier == 'ToggleSidebar' OR label IN {'Show Sidebar', 'Hide Sidebar'}")).firstMatch
            if !sidebar.waitForExistence(timeout: 5) && !(readout.division == "horizontal" && toggle.exists) {
                return ["no sidebar at regular"]
            }
            return []
        }
        var problems: [String] = []
        if !app.navigationBars["Macs"].waitForExistence(timeout: 5) { problems.append("no Macs bar at compact") }
        if sidebar.exists { problems.append("sidebar at compact") }
        return problems
    }

    /// X1 / X5: standard, no fold marker, the sidebar shown, and the terminal across the window's middle.
    private func flatProblems(row: String) -> [String] {
        var problems: [String] = []
        tapWhenReady(sessionRow("shell"), timeout: 20)
        let terminal = terminal("shell").firstMatch
        if !terminal.waitForExistence(timeout: 20) { problems.append("terminal missing") }
        if !element(labelContains: "· Live").waitForExistence(timeout: 20) { problems.append("never Live") }
        sleep(1)
        let mode = arrangementMode()
        if mode != "standard" { problems.append("arrangement \(mode)") }
        if element("duo.fold").exists { problems.append("duo.fold shown") }
        if !sidebar.exists { problems.append("no sidebar") }
        let term = terminal.frame, mid = window.midX
        // The inactive fold is a 40-point band across the middle: the terminal must run through it.
        if !(term.minX < mid - 20 && term.maxX > mid + 20) { problems.append("terminal \(term) does not span \(mid)") }
        shot("duo-\(row)-flat")
        detail = "terminal=\(term) window=\(window) sidebar=\(sidebar.frame)"
        return problems
    }

    /// The key bar and Jump to Bottom keep a strict gap from every camera cut-out.
    private func occlusionProblems() -> [String] {
        var problems: [String] = []
        let controls = [element("keybar.esc"), app.buttons["Jump to Bottom"].firstMatch].filter(\.exists)
        for frame in occlusionFrames() {
            for control in controls where !apart(control.frame, frame) {
                problems.append("\(control.identifier.isEmpty ? control.label : control.identifier) touches \(frame)")
            }
        }
        return problems
    }

    /// requirePose, watching for Reconnecting... while it waits. Returns whether it ever appeared.
    private func requirePoseWatching(_ name: String, until: (DuoReadout) -> Bool) throws -> Bool {
        let reconnecting = element(labelContains: "Reconnecting...")
        if readout(timeout: 2, until: until) != nil { return reconnecting.exists }
        let secs = TimeInterval(env("PORTTY_UI_POSE_SECS")) ?? 0
        guard secs > 0 else { throw XCTSkip("needs pose \(name): set UI_POSE_SECS") }
        XCTAssertEqual(mac("pose \(name)"), "ok")
        var saw = false
        let deadline = Date().addingTimeInterval(secs)
        while Date() < deadline {
            saw = saw || reconnecting.exists
            if readout(timeout: 0.1, until: until) != nil { return saw || reconnecting.exists }
        }
        throw PoseNotReached(name: name)
    }

    private func finish(_ row: String, _ problems: [String]) {
        reportDuo(row, problems.isEmpty ? "pass" : "fail",
                  problems.isEmpty ? "\(arrangementMode()) \(detail)" : (problems + [detail]).joined(separator: "; "))
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "; "))
    }
}
