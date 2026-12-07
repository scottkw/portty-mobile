import Testing
@testable import Portty

/// Plan 06-04 (UI-SPEC U-08, RESEARCH Pitfall 3): on vertical bars iOS draws the navigation title and subtitle, not a
/// principal view, so the surfaces put their name and status there. SurfaceTitle only arranges the existing strings.
@Suite("DuoTitleTests")
struct DuoTitleTests {
    @Test func terminalTitle() {
        let title = SurfaceTitle.terminal(session: "shell", mac: "demo-studio", status: "Live")
        #expect(title.title == "shell")
        #expect(title.subtitle == "demo-studio · Live")
    }

    @Test(arguments: ["Desktop · Live", "Desktop · Live · View Only", "Guest · Waiting for approval"])
    func desktopTitle(statusLine: String) {
        let title = SurfaceTitle.desktop(mac: "demo-studio", statusLine: statusLine)
        #expect(title.title == "demo-studio")
        #expect(title.subtitle == statusLine)
    }

    @Test func principalOnlyWithHorizontalBars() {
        #expect(SurfaceTitle.usesPrincipal(verticalBars: false))
        #expect(!SurfaceTitle.usesPrincipal(verticalBars: true))
    }

    /// IN-01: horizontal bars show the subtitle once, in the principal; vertical bars give it to the system.
    @Test func systemSubtitleOnlyWithVerticalBars() {
        #expect(SurfaceTitle.systemSubtitle("demo-studio · Live", verticalBars: false) == "")
        #expect(SurfaceTitle.systemSubtitle("demo-studio · Live", verticalBars: true) == "demo-studio · Live")
    }
}
