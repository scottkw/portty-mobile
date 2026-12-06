import Foundation
import PorttyKit
import Testing
@testable import Portty

/// Plan 05-06 (STORE-02): one table owns every host-list dead end, and each row and banner reads it.
@MainActor
@Suite("DeadEndTests")
struct DeadEndTests {
    static let all: [DeadEnd] = [.noMacFound, .keyExpired, .keyExpiring(days: 0), .keyExpiring(days: 1),
                                 .keyExpiring(days: 5), .clientRejected, .macAsleep, .tailscaleOff, .otherAccount,
                                 .notRunningPortty, .nothingShared, .nothingSharedHedged, .refreshFailed]

    private func row(_ state: HostState, seenPortty: Bool = true) throws -> HostRowContent {
        HostRowContent.make(entry: try HostDirectoryTests.entry(state, seenPortty: seenPortty, desktopAlways: false))
    }

    @Test func macRowsTakeTheirCopyAndOneActionFromTheTable() throws {
        let off = try row(.tailscaleOff)
        #expect(off.statusLabel == "Tailscale off")
        #expect(off.explanation == "This device isn't connected to Tailscale. Open the Tailscale app and connect, then pull down to refresh.")
        #expect(off.action == .getTailscale)

        let other = try row(.otherAccount)
        #expect(other.explanation == DeadEnd.otherAccount.body)
        #expect(other.action == nil)

        let notPortty = try row(.notRunningPortty)
        #expect(notPortty.explanation == DeadEnd.notRunningPortty.body)
        #expect(notPortty.action == .getPortty)

        let unreachable = try row(.unreachable)
        #expect(unreachable.explanation == DeadEnd.macAsleep.body)
        #expect(unreachable.action == .checkMacAgain)
    }

    @Test func nothingSharedKeepsThePhase2Copy() throws {
        #expect(try row(.nothingShared).explanation ==
            "Portty is running, but nothing is shared from this Mac. Share a session in Portty on the Mac, then pull down to refresh.")
        #expect(try row(.nothingShared, seenPortty: false).explanation ==
            "This Mac refused the connection. Share a session in Portty on this Mac, or open Portty on it, then pull down to refresh.")
        #expect(try row(.nothingShared).action == nil)
    }

    @Test func credentialBannersReadTheTable() {
        #expect(CredentialBanner.expired.deadEnd(for: .apiKey) == .keyExpired)
        #expect(CredentialBanner.expired.deadEnd(for: .oauthClient) == .clientRejected)
        for days in [0, 1, 5] {
            #expect(CredentialBanner.expiring(days).deadEnd(for: .apiKey) == .keyExpiring(days: days))
        }
        #expect(DeadEnd.keyExpired.title == "Tailscale key expired")
        #expect(DeadEnd.keyExpired.body == "Your cached and typed Macs still work. Replace the key to find new Macs.")
        #expect(DeadEnd.keyExpiring(days: 0).title == "Tailscale key expires today")
        #expect(DeadEnd.keyExpiring(days: 1).title == "Tailscale key expires in 1 day")
        #expect(DeadEnd.keyExpiring(days: 5).title == "Tailscale key expires in 5 days")
        #expect(DeadEnd.keyExpiring(days: 5).body == "Replace it to keep finding new Macs.")
        #expect(DeadEnd.keyExpired.actions == [.replaceKey])
    }

    @Test func noMacFoundOffersRefreshSetupHelpAndDemoInOrder() {
        #expect(DeadEnd.noMacFound.title == "No online Macs found")
        #expect(DeadEnd.noMacFound.body.hasPrefix("Check that your Mac is awake, runs Portty 2.0 or later"))
        #expect(DeadEnd.noMacFound.actions == [.refreshMacs, .setupHelp, .tryDemo])
        #expect(DeadEnd.noMacFound.actions.map(\.title) == ["Refresh Macs", "Setup Help", "Try Demo Mode"])
        #expect(DeadEnd.refreshFailed.actions == [.refreshMacs])
    }

    @Test func noMessageClaimsAMacIsAsleep() {
        for deadEnd in Self.all {
            #expect(!deadEnd.body.contains("is asleep"), "\(deadEnd)")
            #expect(!deadEnd.title.contains("is asleep"), "\(deadEnd)")
            #expect(deadEnd.actions.count <= 3)
        }
        #expect(DeadEnd.macAsleep.body.contains("offline or asleep"))
    }

    @Test func getLinksAreTheFixedAppStoreAndPorttyURLs() {
        #expect(DeadEnd.Action.getTailscale.link?.url.absoluteString == "https://apps.apple.com/app/id1470499037")
        #expect(DeadEnd.Action.getPortty.link?.url.absoluteString == "https://portty.app")
        #expect(DeadEnd.Action.getTailscale.title == "Get Tailscale")
        #expect(DeadEnd.Action.getPortty.title == "Get Portty for Mac")
        #expect(DeadEnd.Action.checkMacAgain.link == nil)
    }
}
