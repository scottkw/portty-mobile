import XCTest

/// Phase 6 plan 06-08 (R03, R04, R06, R09, R11): the Duo pose rows no feature class covers. iPhone Duo only; every row
/// needs a pose (UI_POSE_SECS while someone sets it). C04 needs the real Mac (default ui-sim.sh mode) and types nothing.
final class DuoPoseChecklistUITests: DuoUITestCase {
    private static let refusalToast = "Couldn't open a new window. Close a window, then try again."
    private static let closed = { (r: DuoReadout) in r.horizontal == "compact" && r.division == "none" }
    private static let closedTurned = { (r: DuoReadout) in r.horizontal == "compact" && r.vertical == "compact" }
    private var detail = ""
    private var window: CGRect { app.windows.firstMatch.frame }

    /// C03 (closed, turned): the compact stack; every bar button and the "shell" row inside the window.
    func testC03_ClosedTurned() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        launchDemo()
        let readout = try requirePose("closed-turned", until: Self.closedTurned)
        var problems: [String] = []
        if element("workspace.sidebar").firstMatch.exists { problems.append("sidebar on the outer display") }
        let row = sessionRow("shell")
        tapRevealing(row)
        _ = element(labelContains: "· Live").waitForExistence(timeout: 20)
        // iOS 26 glass bar buttons report isHittable false, so "reachable" is a non-empty frame inside the window.
        let win = window
        let items = (app.navigationBars.buttons.allElementsBoundByIndex + app.toolbars.buttons.allElementsBoundByIndex)
            .filter { $0.exists && !$0.frame.isEmpty }
        for item in items where !win.insetBy(dx: -1, dy: -1).contains(item.frame) {
            problems.append("\(item.label.isEmpty ? item.identifier : item.label) \(item.frame) outside \(win)")
        }
        if items.isEmpty { problems.append("no bar buttons") }
        shot("duo-c03-closed-turned")
        detail = "\(readout.raw) barButtons=\(items.count)"
        finish("C03", problems)
    }

    /// C04 (closed, closed-turned, closed; real Mac): rotating the outer display keeps portty-mobile-spike Live, never
    /// Reconnecting, and the Mac grid at 220x50 after each pose. Types nothing into the session.
    func testC04_ClosedRotateKeepsGrid() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        let macName = env("PORTTY_UI_MAC")
        guard !macName.isEmpty, !macName.hasSuffix(".invalid") else { throw XCTSkip("needs the real Mac (PORTTY_UI_MAC)") }
        app.launchArguments = ["-uitest-reset"]
        app.launch()
        addMac(macName, session: "portty-mobile-spike")
        tapWhenReady(sessionRow("portty-mobile-spike"), timeout: 30)
        var problems: [String] = []
        if !element(labelContains: "· Live").waitForExistence(timeout: 30) { problems.append("never Live") }
        var notes: [String] = []
        for (pose, until) in [("closed", Self.closed), ("closed-turned", Self.closedTurned), ("closed", Self.closed)] {
            let sawReconnecting = try requirePoseWatching(pose, until: until)
            sleep(2)
            if sawReconnecting || element(labelContains: "Reconnecting...").exists { problems.append("Reconnecting... at \(pose)") }
            if !element(labelContains: "· Live").exists { problems.append("not Live at \(pose)") }
            let grid = mac("grid")
            if grid != "GRID 220x50" { problems.append("\(pose): \(grid)") }
            notes.append("\(pose): \(grid)")
        }
        shot("duo-c04-rotate-grid")
        detail = notes.joined(separator: "; ")
        finish("C04", problems)
    }

    /// C06 (open, turned): sidebar and detail with horizontal bars and no fold marker.
    func testC06_OpenTurned() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        launchDemo()
        let readout = try requirePose("open-turned") {
            $0.division == "inactive" && $0.horizontal == "regular" && !$0.verticalBars
        }
        var problems: [String] = []
        tapWhenReady(sessionRow("shell"), timeout: 20)
        if !terminal("shell").firstMatch.waitForExistence(timeout: 20) { problems.append("terminal missing") }
        if !element("workspace.sidebar").firstMatch.waitForExistence(timeout: 5) { problems.append("no sidebar") }
        if element("duo.fold").exists { problems.append("duo.fold shown") }
        let mode = arrangementMode()
        if mode != "standard" { problems.append("arrangement \(mode)") }
        shot("duo-c06-open-turned")
        detail = "\(readout.raw) terminal=\(terminal("shell").firstMatch.frame)"
        finish("C06", problems)
    }

    /// C09 (propped up, Laptop mode off as reset leaves it): standard arrangement, the terminal above the fold with a
    /// strict gap (U-06 as built), no laptop controls.
    func testC09_ProppedUpToggleOff() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        launchDemo()
        try requirePose("laptop") { $0.division == "horizontal" }
        var problems: [String] = []
        tapWhenReady(sessionRow("shell"), timeout: 20)
        let terminal = terminal("shell").firstMatch
        if !terminal.waitForExistence(timeout: 20) { problems.append("terminal missing") }
        if let fold = settledFoldFrame() {
            _ = settledFrame(terminal)
            if !(terminal.frame.maxY < fold.minY) {  // strictly above: a shared edge counts as touching
                print(app.debugDescription)  // the script redacts names from the log
                problems.append("terminal \(terminal.frame) not above the fold \(fold)")
            }
            detail = "terminal=\(terminal.frame) fold=\(fold)"
        } else {
            problems.append("fold never settled: \(foldFrame().map { "\($0)" } ?? "none")")
        }
        let mode = arrangementMode()
        if mode != "standard" { problems.append("arrangement \(mode)") }
        if element("laptop.controls").exists { problems.append("laptop.controls shown with the toggle off") }
        shot("duo-c09-propped-toggle-off")
        finish("C09", problems)
    }

    /// C11 (closed, then open): what "Open in New Window" on the scripted "shell" row does in each pose. Closed first,
    /// so the outer display never shows a second scene's "2 Views Open" picker. Closed: absent, the refusal toast, or
    /// (as X3 observed in the Simulator) a new window on the shell session; never an alert. Open: one more window, on
    /// the shell session.
    /// Leaves extra scenes behind: uninstall the app before the next outer-display row.
    func testC11_WindowsByPose() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        app.launchArguments = ["-uitest-reset", "-uitest-scripted"]  // demo rows never offer a new window
        app.launch()
        try requirePose("closed", until: Self.closed)
        addMac("studio.example", session: "shell")
        var problems: [String] = []
        let closedOutcome = newWindowOutcome(&problems)
        if closedOutcome.hasPrefix("new window") { frontShowsShell("closed", &problems) }
        try requirePose("open") { $0.division == "inactive" && $0.horizontal == "regular" }
        let before = windowCount
        openInNewWindow(frontRow("shell"))
        if !waitForWindowCount(before + 1) { problems.append("open: windowCount \(before) -> \(windowCount)") }
        frontShowsShell("open", &problems)
        if app.alerts.count > 0 { problems.append("open: alert shown") }
        shot("duo-c11-windows-open")
        let titles = app.descendants(matching: .any).matching(identifier: "workspace.windowTitle").allElementsBoundByIndex
            .map { $0.value as? String ?? "" }
        detail = "closed: \(closedOutcome); open: \(before) -> \(windowCount); window titles \(titles)"
        finish("C11", problems)
    }

    /// Every scene is in the tree at the same frame, the one in front first (a tap at a shared point reached window 0
    /// with 2 and 3 windows), and a window can come forward with its sidebar collapsed: use that window's row.
    private func frontRow(_ session: String) -> XCUIElement {
        let front = app.windows.firstMatch
        let row = front.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", session + ",")).firstMatch
        if !row.waitForExistence(timeout: 3), front.buttons["Show Sidebar"].exists { front.buttons["Show Sidebar"].tap() }
        return row
    }

    /// The new window comes up in front on the session it was opened from, not the placeholder: on the Duo (a phone)
    /// it used to start on the last surface, here none (duo-new-window-blank).
    private func frontShowsShell(_ step: String, _ problems: inout [String]) {
        let front = app.windows.firstMatch
        let title = front.descendants(matching: .any)["workspace.windowTitle"].firstMatch
        let terminal = front.descendants(matching: .any)["shell terminal"]
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline && !(terminal.exists && title.exists && title.value as? String == "shell") { usleep(250_000) }
        let shown = title.exists ? title.value as? String ?? "" : "-"
        if !terminal.exists || shown != "shell" { problems.append("\(step): new window shows '\(shown)', not the shell session") }
    }

    /// Touch and hold "shell"; choose "Open in New Window" if offered. Returns what happened.
    private func newWindowOutcome(_ problems: inout [String]) -> String {
        let row = sessionRow("shell")
        guard row.waitForExistence(timeout: 20) else {
            problems.append("closed: shell missing")
            return "no row"
        }
        let before = windowCount
        row.press(forDuration: 1.2)
        let item = app.buttons["Open in New Window"].firstMatch
        guard item.waitForExistence(timeout: 3) else { return "absent" }
        item.tap()
        let toast = element("toast.text").firstMatch
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline && app.alerts.count == 0 && !toast.exists && windowCount <= before { usleep(250_000) }
        if app.alerts.count > 0 {
            problems.append("closed: alert shown")
            return "alert"
        }
        if toast.exists {
            if toast.label != Self.refusalToast { problems.append("closed: toast '\(toast.label)'") }
            return "refused with toast"
        }
        if windowCount > before { return "new window (\(before) -> \(windowCount))" }
        problems.append("closed: neither a window nor the toast")
        return "nothing"
    }

    private func finish(_ row: String, _ problems: [String]) {
        reportDuo(row, problems.isEmpty ? "pass" : "fail",
                  problems.isEmpty ? "\(arrangementMode()) \(detail)" : (problems + [detail]).joined(separator: "; "))
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "; "))
    }
}
