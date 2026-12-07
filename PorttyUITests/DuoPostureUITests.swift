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
        if readout.horizontal == "regular" {
            if !element("workspace.sidebar").waitForExistence(timeout: 5) { problems.append("no sidebar at regular") }
        } else {
            if !app.navigationBars["Macs"].waitForExistence(timeout: 5) { problems.append("no Macs bar at compact") }
            if element("workspace.sidebar").exists { problems.append("sidebar at compact") }
        }
        reportDuo("D01", problems.isEmpty ? "pass" : "fail",
                  problems.isEmpty ? "\(mode) \(readout.raw)" : problems.joined(separator: "; "))
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "; "))
    }
}
