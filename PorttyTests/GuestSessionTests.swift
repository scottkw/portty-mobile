import Foundation
import PorttyKit
import Synchronization
import Testing
import UIKit
@testable import Portty

/// A guest desktop through the real bundled page and the native relay, against a scripted share server (GUEST-01,
/// GUEST-02). Nothing here reaches a real Mac.
@MainActor
@Suite("GuestSessionTests")
struct GuestSessionTests {
    /// The approved non-routable example name; the token is planted so its absence can be checked.
    static let token = "PLANTED-GUEST-TOKEN-9f2e"
    static let linkText = "https://my-mac.tailnet.ts.net:7444/desktop/guest/?cap=\(token)"

    static func link() throws -> GuestLink { try GuestLink.parse(linkText).get() }

    static func backend(_ guest: [GuestScenario]) -> ScriptedMacBackend {
        ScriptedMacBackend(script: MacScript(
            probe: MacProbe(sessions: [], desktopAlways: false), sessionCaps: [:], desktopCap: nil,
            terminal: [], desktop: [], guest: guest))
    }

    static func model(_ backend: ScriptedMacBackend) throws -> DesktopSessionModel {
        let link = try link()
        return DesktopSessionModel(host: try MacHost(link.host), backend: backend, mode: .guest(link))
    }

    private func wait(_ timeout: Duration, until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    @Test func scriptedGuestReachesWaiting() async throws {
        let backend = Self.backend([.waiting])
        let model = try Self.model(backend)
        let host = ViewerWebHost(model: model)
        let window = try DesktopSliceTests.show(host)
        defer {
            host.tearDown()
            window.isHidden = true
        }

        #expect(await wait(.seconds(10)) { model.guestAdmission == .waiting })
        #expect(backend.guestHelloCount == 1)
        #expect(backend.guestOpenCount == 1)
        #expect(backend.desktopMintCount == 0)
        await model.stop()
    }
}
