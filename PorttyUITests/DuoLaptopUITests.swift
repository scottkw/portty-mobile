import XCTest

/// Phase 6 plan 06-05 (DUO-05): the experimental laptop mode for terminals. L0 runs on the iPhone and iPad (no hinge,
/// no setting); the iPad rows use the synthetic horizontal fold (`-uitest-fold horizontal`), which proves the app's
/// arrangement, not a real Duo; L8-L10 need the real propped-up pose (UI_POSE_SECS).
/// Demo Mode has no Settings (UI-SPEC U-06), so the toggle is turned on from a plain launch: rows that change it
/// mid-session use the fake `studio` Mac (`-uitest-scripted`), and the read-only row enters Demo from Settings.
final class DuoLaptopUITests: DuoUITestCase {
    private var detail = ""
    private var toggle: XCUIElement { app.switches["settings.laptopMode.toggle"].firstMatch }
    private var lower: XCUIElement { element("laptop.lower").firstMatch }
    private var controls: XCUIElement { element("laptop.controls").firstMatch }
    private var esc: XCUIElement { element("keybar.escape").firstMatch }
    private var findButtons: XCUIElementQuery { app.buttons.matching(NSPredicate(format: "label == 'Find in Scrollback'")) }

    /// L0 (iPhone, iPad): no hinge reported, so Settings has no iPhone Duo section at all (absent, not disabled).
    func testL0_NoToggleWithoutHinge() throws {
        guard !isDuo else { throw XCTSkip("iPhone and iPad only") }
        launch(reset: true)
        openSettings()
        var problems: [String] = []
        if header.exists { problems.append("iPhone Duo header shown") }
        if toggle.exists { problems.append("laptop toggle shown") }
        shot("duo-l0-settings")
        detail = "settings without a hinge"
        finish("L0", problems)
    }

    /// L1 (iPad, synthetic horizontal fold): off by default; turned on, the terminal sits above the fold and the
    /// controls row and key bar below it, each control once.
    func testL1_LaptopTerminalBelowFold() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        var problems = enterLaptop()
        problems += laptopProblems()
        shot("duo-l1-laptop")
        finish("L1", problems)
    }

    // MARK: Helpers

    private var header: XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label ==[c] 'iPhone Duo'")).firstMatch
    }

    private func openSettings() {
        tapWhenReady(app.navigationBars["Macs"].buttons["Settings"])
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), "Settings did not open")
    }

    private func closeSettings() {
        tapWhenReady(app.buttons["Close Settings"])
        _ = waitForNonExistence(app.navigationBars["Settings"], timeout: 5)
    }

    /// Flips the toggle through its inner switch (the row's centre does not flip an iOS 26 Toggle). Returns the value.
    @discardableResult
    private func setToggle(_ on: Bool) -> Bool {
        let want = on ? "1" : "0"
        if (toggle.value as? String) != want { tapWhenReady(toggle.switches.firstMatch) }
        return waitFor { (self.toggle.value as? String) == want }
    }

    /// Fresh launch with the synthetic fold, the toggle checked off and turned on in Settings, the fake studio Mac added
    /// and its writable "shell" Live. Returns problems found on the way.
    private func enterLaptop() -> [String] {
        launch(reset: true, extra: ["-uitest-scripted", "-uitest-fold", "horizontal"])
        var problems: [String] = []
        openSettings()
        if !header.waitForExistence(timeout: 5) { problems.append("no iPhone Duo header") }
        if !toggle.waitForExistence(timeout: 5) { return problems + ["no laptop toggle"] }
        if (toggle.value as? String) != "0" { problems.append("toggle not off by default (\(toggle.value ?? "-"))") }
        if !setToggle(true) { problems.append("toggle did not turn on") }
        closeSettings()
        addStudio()
        openShell()
        if !waitFor(10, { self.arrangementMode() == "laptop" }) { problems.append("arrangement \(arrangementMode())") }
        return problems
    }

    /// The fake studio Mac by name; Return submits (the sheet's button can sit under the keyboard).
    private func addStudio() {
        app.openAddMacs()
        tapWhenReady(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Type a Mac name")).firstMatch)
        let field = app.textFields.firstMatch
        tapWhenReady(field)
        field.typeText("studio.example\n")
        XCTAssertTrue(sessionRow("shell").waitForExistence(timeout: 30), "shell never listed")
    }

    /// Opens "shell" and waits for Live; hides a software keyboard so the lower region shows its resting layout.
    private func openShell() {
        tapWhenReady(sessionRow("shell"), timeout: 20)
        XCTAssertTrue(element(labelContains: "· Live").waitForExistence(timeout: 20), "shell never Live")
        sleep(1)
        if app.keyboards.firstMatch.exists, element("keybar.hide").exists { element("keybar.hide").tap() }
    }

    /// The L1 geometry: terminal above the fold, controls row and key bar below it inside laptop.lower, Find once.
    private func laptopProblems() -> [String] {
        var problems: [String] = []
        guard let fold = foldFrame() else { return ["no duo.fold"] }
        let terminal = terminal("shell").firstMatch
        for (what, e) in [("laptop.lower", lower), ("laptop.controls", controls), ("keybar.escape", esc), ("terminal", terminal)]
        where !e.waitForExistence(timeout: 5) {
            problems.append("\(what) missing")
        }
        guard problems.isEmpty else {
            print(app.debugDescription)
            return problems
        }
        if !lower.frame.insetBy(dx: -1, dy: -1).contains(esc.frame) { problems.append("keybar.escape \(esc.frame) outside \(lower.frame)") }
        for (what, e) in [("terminal", terminal), ("laptop.controls", controls), ("keybar.escape", esc), ("laptop.lower", lower)]
        where !apart(e.frame, fold) {
            problems.append("\(what) \(e.frame) touches the fold \(fold)")
        }
        if !(terminal.frame.maxY < fold.minY) { problems.append("terminal \(terminal.frame) not above the fold \(fold)") }
        if !(lower.frame.minY > fold.maxY) { problems.append("laptop.lower \(lower.frame) not below the fold \(fold)") }
        if findButtons.count != 1 { problems.append("\(findButtons.count) Find in Scrollback buttons") }
        detail = "fold=\(fold) terminal=\(terminal.frame) controls=\(controls.frame) esc=\(esc.frame) lower=\(lower.frame)"
        return problems
    }

    private func waitFor(_ timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            usleep(200_000)
        }
        return condition()
    }

    private func finish(_ row: String, _ problems: [String]) {
        reportDuo(row, problems.isEmpty ? "pass" : "fail",
                  problems.isEmpty ? "\(arrangementMode()) \(detail)" : (problems + [detail]).joined(separator: "; "))
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "; "))
    }
}
