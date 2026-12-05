import Foundation
import PorttyKit
import SwiftUI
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

    static func backend(
        _ guest: [GuestScenario], failures: [MacBackendError] = [], check: GuestCheckResult = .ok
    ) -> ScriptedMacBackend {
        ScriptedMacBackend(script: MacScript(
            probe: MacProbe(sessions: [], desktopAlways: false), sessionCaps: [:], desktopCap: nil,
            terminal: [], desktop: [], guest: guest, guestOpenFailures: failures, guestCheckResult: check))
    }

    /// Shows a guest model's real page in a window; `run` gets the posted messages. Tears both down afterwards.
    private func hosted(_ model: DesktopSessionModel, _ run: (Texts) async throws -> Void) async throws {
        let host = ViewerWebHost(model: model)
        let posted = Texts()
        let deliver = model.post
        model.post = { json in
            posted.append(json)
            deliver(json)
        }
        let window = try DesktopSliceTests.show(host)
        defer {
            host.tearDown()
            window.isHidden = true
        }
        try await run(posted)
        await model.stop()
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

    /// T-05-06: over the whole waiting scenario, nothing native posts to the page names the token, the link or the Mac.
    @Test func guestTokenNeverReachesPage() async throws {
        let backend = Self.backend([.waiting])
        let model = try Self.model(backend)
        let host = ViewerWebHost(model: model)
        let posted = Texts()
        let deliver = model.post
        model.post = { json in
            posted.append(json)
            deliver(json)
        }
        let window = try DesktopSliceTests.show(host)
        defer {
            host.tearDown()
            window.isHidden = true
        }

        #expect(await wait(.seconds(10)) { model.guestAdmission == .waiting })
        // init, opened, the hello and the admission at least; the init tells the page it is a guest.
        #expect(posted.all.count >= 4)
        #expect(posted.all.contains { $0.contains(#""c":"init""#) && $0.contains(#""mode":"guest""#) })
        for json in posted.all {
            for secret in [Self.token, "cap=", "http", "wss:", "ts.net", "my-mac"] {
                #expect(!json.contains(secret), "a page message carries \(secret == Self.token ? "the token" : secret)")
            }
        }
        await model.stop()
    }

    /// T-05-42: a guest that was never admitted never redials (each redial would ask the Mac's owner to Admit again):
    /// it ends as Can't reach, while an own-account desktop still redials.
    @Test func guestNeverRedialsBeforeAdmission() async throws {
        let guest = try Self.model(Self.backend([.waiting]))
        guest.post = { _ in }
        guest.tailscaleUp = { false }
        #expect(await guest.handle(#"{"v":1,"t":"beforeRedial"}"#) == "stop")
        #expect(guest.guestEnded == .unreachable(tailscaleOff: true))
        #expect(await guest.handle(#"{"v":1,"t":"check"}"#) == "retry")
        #expect(await guest.handle(#"{"v":1,"t":"beforeRedial"}"#) == "stop")
        #expect(guest.guestEnded == .unreachable(tailscaleOff: true))

        let own = DesktopSessionModel(host: try MacHost("mac.example.invalid"), backend: Self.backend([]))
        own.post = { _ in }
        #expect(await own.handle(#"{"v":1,"t":"beforeRedial"}"#) == "go")
    }

    /// A guest's 4401 is a link that is gone: posted to the page as 4401 (its client ends on it), never turned into the
    /// own-account 1012 redial, and the screen goes final at once.
    @Test func guestTokenInvalidCloseIsFinal() async throws {
        let backend = Self.backend([.tokenInvalidClose])
        let model = try Self.model(backend)
        let posted = Texts()
        model.post = { posted.append($0) }
        _ = await model.handle(#"{"v":1,"t":"signal.open","n":1}"#)
        #expect(await wait(.seconds(5)) { posted.all.contains { $0.contains(#""k":"opened""#) } })
        _ = await model.handle(#"{"v":1,"t":"signal.send","n":1,"frame":"{\"type\":\"hello\",\"v\":1}"}"#)
        #expect(await wait(.seconds(5)) { posted.all.contains { $0.contains(#""k":"close""#) } })
        #expect(posted.all.contains { $0.contains(#""code":4401"#) })
        #expect(!posted.all.contains { $0.contains(#""code":1012"#) })
        #expect(model.guestEnded == .linkInvalid)
        #expect(posted.all.contains { $0.contains(#""c":"suspend""#) })
        #expect(backend.guestOpenCount == 1)
        #expect(backend.desktopMintCount == 0)
    }

    /// The host denies a waiting guest: one final state, the page stops, and nothing redials (GUEST-03, D-16).
    @Test func scriptedDenyEndsWithoutRedial() async throws {
        let backend = Self.backend([.deny])
        let model = try Self.model(backend)
        let host = ViewerWebHost(model: model)
        let posted = Texts()
        let deliver = model.post
        model.post = { json in
            posted.append(json)
            deliver(json)
        }
        let window = try DesktopSliceTests.show(host)
        defer {
            host.tearDown()
            window.isHidden = true
        }

        #expect(await wait(.seconds(10)) { model.guestEnded == .denied })
        #expect(posted.all.contains { $0.contains(#""c":"suspend""#) })
        try await Task.sleep(for: .seconds(3))
        #expect(backend.guestOpenCount == 1)
        #expect(model.guestEnded == .denied)
        await model.stop()
    }

    struct Ending: Sendable, CustomTestStringConvertible {
        let name: String
        var guest: [GuestScenario] = [.waiting]
        var failures: [MacBackendError] = []
        var check = GuestCheckResult.ok
        var tailscaleUp = true
        let expected: GuestEnd
        /// How many /desktop/guest/check calls native makes.
        var checks = 0
        var testDescription: String { name }
    }

    nonisolated static let endings: [Ending] = [
        Ending(name: "admit timeout 4431", guest: [.admitTimeout], expected: .admitTimeout),
        Ending(name: "revoked 4432", guest: [.revoke], expected: .revoked),
        Ending(name: "share ended 4433", guest: [.shareEnded], expected: .shareEnded),
        Ending(name: "share ended 4410", guest: [.shareEnded4410], expected: .shareEnded),
        Ending(name: "token invalid 4401", guest: [.tokenInvalidClose], expected: .linkInvalid),
        Ending(name: "replaced 4434", guest: [.replaced], expected: .replaced),
        Ending(name: "full 4429", guest: [.full], expected: .tooManyViewers),
        Ending(name: "dropped while waiting", guest: [.waitingThenDrop], expected: .lostWhileWaiting),
        Ending(name: "refused 401", failures: [.handshakeRefused(status: 401, porttyMarker: true)], expected: .linkInvalid),
        Ending(name: "refused 410", failures: [.handshakeRefused(status: 410, porttyMarker: true)], expected: .linkInvalid),
        Ending(name: "refused 403", failures: [.handshakeRefused(status: 403, porttyMarker: false)], expected: .deviceNotAllowed),
        Ending(name: "refused 429", failures: [.handshakeRefused(status: 429, porttyMarker: true)], expected: .tooManyViewers),
        Ending(
            name: "no status, check 401", failures: [.handshakeRefused(status: nil, porttyMarker: false)],
            check: .linkInvalid(status: 401), expected: .linkInvalid, checks: 1),
        Ending(
            name: "no status, check 403", failures: [.handshakeRefused(status: nil, porttyMarker: false)], check: .refused,
            expected: .deviceNotAllowed, checks: 1),
        Ending(
            name: "unreachable, Tailscale off", failures: [.unreachable(.offline)], tailscaleUp: false,
            expected: .unreachable(tailscaleOff: true)),
    ]

    /// Every close code, refusal and check answer the share server can give ends in its one final state, through the
    /// real page, with a single guest open and no redial (GUEST-03, D-14, D-15, RESEARCH Q4).
    @Test(arguments: endings)
    func scriptedEndings(row: Ending) async throws {
        let backend = Self.backend(row.guest, failures: row.failures, check: row.check)
        let model = try Self.model(backend)
        model.tailscaleUp = { row.tailscaleUp }
        try await hosted(model) { posted in
            #expect(await wait(.seconds(10)) { model.guestEnded == row.expected }, "ended \(String(describing: model.guestEnded))")
            #expect(posted.all.contains { $0.contains(#""c":"suspend""#) })
            // Past the page's first redial delay (1 s): nothing opened again.
            try await Task.sleep(for: .seconds(2))
            #expect(backend.guestOpenCount == 1)
            #expect(backend.guestCheckCount == row.checks)
            #expect(model.guestEnded == row.expected)
        }
    }

    /// Chrome follows the latest rights message, never an assumed view-only (GUEST-02, RESEARCH Pitfall 5).
    @Test(arguments: [(GuestScenario.admitGrant, true), (.admittedViewOnly, false)])
    func scriptedRightsFollowTheLatestMessage(scenario: GuestScenario, granted: Bool) async throws {
        let backend = Self.backend([scenario])
        let model = try Self.model(backend)
        try await hosted(model) { _ in
            #expect(await wait(.seconds(10)) { model.guestAdmission == .admitted })
            #expect(await wait(.seconds(5)) { model.rights?.control == granted && model.rights?.clipboard == granted })
            try await Task.sleep(for: .seconds(1))
            #expect(model.rights?.control == granted)
            #expect(model.rights?.clipboard == granted)
            #expect(model.mode == (granted ? .control : .view))
            #expect(model.guestEnded == nil)
            #expect(backend.guestOpenCount == 1)
        }
    }

    /// An admitted guest's socket drops: the page redials through its own backoff, the Mac re-admits it silently, and the
    /// chrome follows the restored rights (RESEARCH Q4, Pitfall 5).
    @Test func scriptedBlipReadmits() async throws {
        let backend = Self.backend([.blip, .readmit])
        let model = try Self.model(backend)
        let secondOpened = Mutex(false)
        let waitingAfterBlip = Mutex(false)
        model.onPageMessage = { message in
            switch message {
            case .signalOpen(let n) where n >= 2: secondOpened.withLock { $0 = true }
            case .event("admission", let json) where json.contains("waiting"):
                if secondOpened.withLock({ $0 }) { waitingAfterBlip.withLock { $0 = true } }
            default: break
            }
        }
        try await hosted(model) { _ in
            #expect(await wait(.seconds(15)) {
                backend.guestOpenCount == 2 && backend.guestHelloCount == 2 && model.guestAdmission == .admitted
                    && model.rights?.control == true
            })
            try await Task.sleep(for: .seconds(1))
            #expect(backend.guestOpenCount == 2)
            #expect(model.guestEnded == nil)
            #expect(model.guestAdmission == .admitted)
            #expect(model.rights?.control == true)
            #expect(model.rights?.clipboard == true)
            #expect(!waitingAfterBlip.withLock { $0 })
        }
    }

    /// Background ends a guest connection; coming back resumes nothing, and only Reconnect starts exactly one new
    /// connection (CONTEXT D-16).
    @Test func backgroundNeverRedials() async throws {
        let backend = Self.backend([.admittedViewOnly])
        let model = try Self.model(backend)
        try await hosted(model) { posted in
            #expect(await wait(.seconds(10)) { model.guestAdmission == .admitted })
            let before = posted.all.count
            model.scene(.background)
            #expect(model.guestEnded == .backgrounded)
            #expect(posted.all.dropFirst(before).contains { $0.contains(#""c":"suspend""#) })
            model.scene(.active)
            try await Task.sleep(for: .seconds(2))
            #expect(!posted.all.dropFirst(before).contains { $0.contains(#""c":"resume""#) })
            #expect(backend.guestOpenCount == 1)
            #expect(model.guestEnded == .backgrounded)

            model.tryAgain()
            model.tryAgain()
            #expect(model.guestEnded == nil)
            #expect(posted.all.dropFirst(before).filter { $0.contains(#""c":"resume""#) }.count == 1)
            #expect(await wait(.seconds(10)) { backend.guestOpenCount == 2 && model.guestAdmission == .admitted })
            try await Task.sleep(for: .seconds(2))
            #expect(backend.guestOpenCount == 2)
            #expect(model.guestEnded == nil)
        }
    }

    /// An admission event without a known state changes nothing (and the model logs no event payload).
    @Test func malformedAdmissionIgnored() async throws {
        let model = try Self.model(Self.backend([.waiting]))
        model.post = { _ in }
        _ = await model.handle(#"{"v":1,"t":"event","e":"admission","d":{"state":"waiting"}}"#)
        #expect(model.guestAdmission == .waiting)
        for d in [#"{}"#, #"{"state":"bogus"}"#, #"{"state":null}"#, #"{"state":{"x":1}}"#] {
            _ = await model.handle(#"{"v":1,"t":"event","e":"admission","d":\#(d)}"#)
            #expect(model.guestAdmission == .waiting)
        }
        // An own-account desktop never takes an admission.
        let own = DesktopSessionModel(host: try MacHost("mac.example.invalid"), backend: Self.backend([]))
        _ = await own.handle(#"{"v":1,"t":"event","e":"admission","d":{"state":"admitted"}}"#)
        #expect(own.guestAdmission == nil)
    }
}

private final class Texts: Sendable {
    private let store = Mutex<[String]>([])
    var all: [String] { store.withLock { $0 } }
    func append(_ text: String) { store.withLock { $0.append(text) } }
}
