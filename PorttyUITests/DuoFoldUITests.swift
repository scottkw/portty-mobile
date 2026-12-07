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
