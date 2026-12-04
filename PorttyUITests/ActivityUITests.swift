import XCTest

/// Plan 04-03: activity banners (QUICK-04). Runs against the fake Mac `studio`, whose shell answers `printf '...'`
/// like a real one, so no key reaches the real Mac:
/// `UI_NO_MAC=1 scripts/ui-sim.sh both -only-testing:PorttyUITests/ActivityUITests`.
final class ActivityUITests: PorttyUITestCase {
    private static let session = "shell"

    private var banner: XCUIElement { element("banner.activity") }

    private func openSession() {
        launch(reset: true, extra: ["-uitest-scripted"])
        addTypedMac("studio.example")
        tapWhenReady(sessionRow(Self.session), timeout: 20)
        XCTAssertTrue(terminal(Self.session).waitForExistence(timeout: 20), "terminal missing")
        XCTAssertTrue(element(labelContains: "· Live").waitForExistence(timeout: 20), "never Live")
        sleep(1)  // past the replay grace
    }

    /// Whether the banner appears within `timeout` with a label holding every one of `texts`.
    private func bannerShows(_ texts: [String], timeout: TimeInterval = 3) -> Bool {
        guard banner.waitForExistence(timeout: timeout) else { return false }
        let labels = banner.descendants(matching: .any).allElementsBoundByIndex.map(\.label).joined(separator: " | ")
        return texts.allSatisfy { labels.contains($0) }
    }

    func testA1_BellBanner() {
        openSession()
        typeInTerminal("printf '\\a'\n")
        let shown = bannerShows(["Bell", Self.session])
        shot("a1-bell-banner")
        let detail = "bell -> banner with session name and Bell \(shown)"
        report("A1", shown ? "pass" : "fail", detail)
        XCTAssertTrue(shown, detail)
    }
}
