import XCTest

/// Phase 6 plan 06-03: book pose (an active vertical fold). The list sits on the leading page and the open surface or
/// the placeholder on the trailing page, with nothing touching the fold. F1-F3 use the iPad's synthetic fold; F4 and
/// F5 need the real book pose on the iPhone Duo (UI_POSE_SECS).
final class DuoFoldUITests: DuoUITestCase {
    private var sidebar: XCUIElement { element("workspace.sidebar").firstMatch }

    /// F1 (iPad): the sidebar reaches the fold, the live terminal sits after it, and the session stays Live.
    func testF1_BookListLeadingTerminalTrailing() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        launchDemo(["-uitest-fold", "vertical"])
        let problems = bookTerminalProblems(row: "F1")
        finish("F1", problems)
    }

    /// F2 (iPad): with nothing open the placeholder sits on the trailing page.
    func testF2_BookPlaceholderTrailing() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        launchDemo(["-uitest-fold", "vertical"])
        finish("F2", placeholderProblems())
    }

    /// F3 (iPad): the demo desktop's stage sits on the trailing page and stays Live. The stage is never touched.
    func testF3_BookDesktopTrailing() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        launchDemo(["-uitest-fold", "vertical"])
        tapWhenReady(app.buttons["Desktop, demo-studio"].firstMatch, timeout: 20)
        let status = element("desktop.status").firstMatch
        var problems: [String] = []
        if !waitForLabel(status, "Desktop · Live", timeout: 15) { problems.append("desktop never Live") }
        let mode = arrangementMode()
        if mode != "book" { problems.append("arrangement \(mode)") }
        if let fold = foldFrame() {
            let stage = element("desktop.stage").firstMatch.frame
            if !apart(stage, fold) { problems.append("stage \(stage) touches the fold") }
            if !(stage.minX > fold.maxX) { problems.append("stage minX \(stage.minX) vs fold maxX \(fold.maxX)") }
            detail = "fold=\(fold) stage=\(stage)"
        } else {
            problems.append("no duo.fold")
        }
        sleep(3)
        if !(status.exists && status.label == "Desktop · Live") { problems.append("left Live") }
        shot("duo-f3-book-desktop")
        finish("F3", problems)
    }

    /// F4 (Duo, real book pose): the F1 assertions on the real fold.
    func testF4_DuoBookTerminal() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        launchDemo()
        try requirePose("book") { $0.division == "vertical" }
        finish("F4", bookTerminalProblems(row: "F4"))
    }

    /// F5 (Duo, real book pose): the F2 assertions on the real fold.
    func testF5_DuoBookPlaceholder() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        launchDemo()
        try requirePose("book") { $0.division == "vertical" }
        finish("F5", placeholderProblems())
    }

    private func placeholderProblems() -> [String] {
        var problems: [String] = []
        if !element("workspace.placeholder").waitForExistence(timeout: 10) { problems.append("no workspace.placeholder") }
        let title = app.staticTexts["Choose a session or desktop"].firstMatch
        if !title.waitForExistence(timeout: 5) { problems.append("no placeholder title") }
        let mode = arrangementMode()
        if mode != "book" { problems.append("arrangement \(mode)") }
        guard let fold = foldFrame() else { return problems + ["no duo.fold"] }
        let text = title.frame
        if !apart(text, fold) { problems.append("placeholder \(text) touches the fold") }
        if !(text.minX > fold.maxX) { problems.append("placeholder minX \(text.minX) vs fold maxX \(fold.maxX)") }
        shot("duo-placeholder-book")
        detail = "fold=\(fold) placeholder=\(text)"
        return problems
    }

    private func waitForLabel(_ element: XCUIElement, _ label: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !(element.exists && element.label == label), Date() < deadline { usleep(250_000) }
        return element.exists && element.label == label
    }

    /// The F1 / F4 assertions on whatever fold the readout shows.
    private func bookTerminalProblems(row: String) -> [String] {
        tapWhenReady(sessionRow("shell"), timeout: 20)
        let terminal = terminal("shell").firstMatch
        var problems: [String] = []
        if !terminal.waitForExistence(timeout: 20) { problems.append("terminal missing") }
        if !element(labelContains: "· Live").waitForExistence(timeout: 20) { problems.append("never Live") }
        sleep(1)
        let mode = arrangementMode()
        if mode != "book" { problems.append("arrangement \(mode)") }
        guard let fold = foldFrame() else { return problems + ["no duo.fold"] }
        let side = sidebar.frame, term = terminal.frame
        if !apart(side, fold) { problems.append("sidebar \(side) touches the fold") }
        if !apart(term, fold) { problems.append("terminal \(term) touches the fold") }
        if !(side.maxX < fold.minX && side.maxX >= fold.minX - 4) {
            problems.append("sidebar maxX \(side.maxX) vs fold minX \(fold.minX)")
        }
        if !(term.minX > fold.maxX) { problems.append("terminal minX \(term.minX) vs fold maxX \(fold.maxX)") }
        sleep(3)
        if !element(labelContains: "· Live").exists { problems.append("left Live") }
        shot("duo-\(row.lowercased())-book-terminal")
        detail = "fold=\(fold) sidebar=\(side) terminal=\(term)"
        return problems
    }

    private var detail = ""

    private func finish(_ row: String, _ problems: [String]) {
        reportDuo(row, problems.isEmpty ? "pass" : "fail",
                  problems.isEmpty ? "\(arrangementMode()) \(detail)" : (problems + [detail]).joined(separator: "; "))
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "; "))
    }
}
