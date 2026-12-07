import XCTest

/// Phase 6 plan 06-02: the posture readout on the iPhone Duo, iPhone and iPad Simulators (Demo Mode, no tailnet).
final class DuoPostureUITests: DuoUITestCase {
    /// D01: the arrangement the app computed from real (or no) regions, and the root layout matches the size class.
    func testD01_DefaultReadout() {
        launchDemo()
        // On the Duo regions arrive a few passes after launch; elsewhere the first measured reading is final.
        let readout = isDuo
            ? self.readout(timeout: 10) { $0.division != "none" || $0.occlusions >= 1 } ?? self.readout()
            : self.readout()
        guard let readout else {
            reportDuo("D01", "fail", "no readout")
            return XCTFail("duo.inputs never parsed")
        }
        var problems: [String] = []
        let mode = arrangementMode()
        if isDuo {
            let expected = readout.division == "vertical" ? "book" : "standard"
            if mode != expected { problems.append("arrangement \(mode), expected \(expected)") }
            if readout.division == "none" && readout.occlusions < 1 { problems.append("the Duo read no region") }
        } else {
            if readout.hinge { problems.append("hinge reported") }
            if readout.division != "none" { problems.append("division \(readout.division)") }
            if mode != "standard" { problems.append("arrangement \(mode)") }
        }
        var sidebarNote = ""
        if readout.horizontal == "regular" {
            let sidebar = element("workspace.sidebar").waitForExistence(timeout: 5)
            // UI-SPEC U-11 (06-03 choice): in the laptop pose (a horizontal fold) the split view may collapse the
            // sidebar; the system's show-sidebar control is then the list affordance.
            let toggle = sidebarToggle.exists
            sidebarNote = " sidebar=\(sidebar ? "shown" : "collapsed") toggle=\(toggle ? "yes" : "no")"
            if !sidebar && !(readout.division == "horizontal" && toggle) { problems.append("no sidebar at regular") }
        } else {
            if !app.navigationBars["Macs"].waitForExistence(timeout: 5) { problems.append("no Macs bar at compact") }
            if element("workspace.sidebar").exists { problems.append("sidebar at compact") }
        }
        reportDuo("D01", problems.isEmpty ? "pass" : "fail",
                  problems.isEmpty ? "\(mode) \(readout.raw)\(sidebarNote)" : problems.joined(separator: "; ") + sidebarNote)
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "; "))
    }

    /// The split view's own Show / Hide Sidebar button.
    private var sidebarToggle: XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == 'ToggleSidebar' OR label IN {'Show Sidebar', 'Hide Sidebar'}"))
            .firstMatch
    }

    /// D02 (iPad): a synthetic vertical fold gives the book arrangement through the real app.
    func testD02_SyntheticVerticalIsBook() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        launchDemo(["-uitest-fold", "vertical"])
        var problems: [String] = []
        let readout = self.readout(timeout: 10) { $0.division == "vertical" }
        if readout == nil { problems.append("readout never division=vertical") }
        if readout?.hinge == false { problems.append("hinge=no") }
        let mode = arrangementMode()
        if mode != "book" { problems.append("arrangement \(mode)") }
        let window = app.windows.firstMatch.frame
        if let fold = foldFrame() {
            if abs(fold.midX - window.midX) > 2 { problems.append("fold midX \(fold.midX) vs window \(window.midX)") }
        } else {
            problems.append("no duo.fold")
        }
        reportDuo("D02", problems.isEmpty ? "pass" : "fail",
                  problems.isEmpty ? "\(mode) fold=\(foldFrame().map { "\($0)" } ?? "-") \(readout?.raw ?? "")"
                      : problems.joined(separator: "; "))
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "; "))
    }

    /// D03 (iPad): a synthetic inactive fold (flat open) stays standard, with no fold marker.
    func testD03_SyntheticInactiveIsStandard() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        launchDemo(["-uitest-fold", "inactive"])
        var problems: [String] = []
        let readout = self.readout(timeout: 10) { $0.division == "inactive" }
        if readout == nil { problems.append("readout never division=inactive") }
        let mode = arrangementMode()
        if mode != "standard" { problems.append("arrangement \(mode)") }
        if element("duo.fold").exists { problems.append("duo.fold shown") }
        reportDuo("D03", problems.isEmpty ? "pass" : "fail",
                  problems.isEmpty ? "\(mode) \(readout?.raw ?? "")" : problems.joined(separator: "; "))
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "; "))
    }
}
