import PorttyKit
import Testing
@testable import Portty

/// The Desktop row and the desktop-only Mac copy (DISC-06, CONTEXT D-10, D-11, UI-SPEC U-05).
@MainActor
struct DesktopRowPresentationTests {
    private func entry(_ state: HostState?, seenPortty: Bool = true, desktopAlways: Bool, checking: Bool = false) throws -> HostEntry {
        try HostDirectoryTests.entry(state, seenPortty: seenPortty, desktopAlways: desktopAlways, checking: checking)
    }

    @Test func desktopOnlyMacSaysNoSharedSessions() throws {
        let e = try entry(.nothingShared, desktopAlways: true)
        #expect(e.showsDesktopRow)
        #expect(HostRowContent.make(entry: e) ==
            HostRowContent(statusLabel: "No shared sessions", symbol: "tray", role: .neutral,
                           explanation: "No sessions are shared from this Mac. Share a session in Portty on the Mac, then pull down to refresh.",
                           action: nil, desktopFooter: nil))
    }

    @Test func nothingSharedWithDesktopOffKeepsPhase2Copy() throws {
        let plain = try entry(.nothingShared, desktopAlways: false)
        #expect(!plain.showsDesktopRow)
        #expect(HostRowContent.make(entry: plain).statusLabel == "Nothing shared")
        #expect(HostRowContent.make(entry: plain).explanation ==
            "Portty is running, but nothing is shared from this Mac. Share a session in Portty on the Mac, then pull down to refresh.")
        let hedged = try entry(.nothingShared, seenPortty: false, desktopAlways: false)
        #expect(HostRowContent.make(entry: hedged).statusLabel == "Nothing shared, or Portty isn't running")
    }

    @Test func readyMacFooterOnlyWhenDesktopOff() throws {
        let off = try entry(.ready, desktopAlways: false)
        #expect(!off.showsDesktopRow)
        #expect(HostRowContent.make(entry: off).desktopFooter ==
            "Desktop is off. Turn on Always-available desktop in Portty on the Mac to open its screen.")
        let on = try entry(.ready, desktopAlways: true)
        #expect(on.showsDesktopRow)
        #expect(HostRowContent.make(entry: on).desktopFooter == nil)
        #expect(HostRowContent.make(entry: on).statusLabel == "Ready")
    }

    @Test func checkingNeverShowsTheDesktopRow() throws {
        let ready = try entry(.ready, desktopAlways: true, checking: true)
        #expect(!ready.showsDesktopRow)
        // A cached Nothing shared keeps the Phase 2 copy under Checking..., because no Desktop row sits above it.
        let nothing = try entry(.nothingShared, desktopAlways: true, checking: true)
        #expect(!nothing.showsDesktopRow)
        #expect(HostRowContent.make(entry: nothing).statusLabel == "Checking...")
        #expect(HostRowContent.make(entry: nothing).explanation?.hasPrefix("Portty is running") == true)
    }
}
