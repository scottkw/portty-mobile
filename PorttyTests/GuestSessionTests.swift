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

    /// T-05-42: until plan 05-04 a guest never redials (each redial would ask the Mac's owner to Admit again), while
    /// an own-account desktop still does.
    @Test func guestNeverRedialsYet() async throws {
        let guest = try Self.model(Self.backend([.waiting]))
        guest.post = { _ in }
        #expect(await guest.handle(#"{"v":1,"t":"beforeRedial"}"#) == "stop")
        #expect(await guest.handle(#"{"v":1,"t":"check"}"#) == "retry")
        #expect(await guest.handle(#"{"v":1,"t":"beforeRedial"}"#) == "stop")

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
        guard case .final = model.status else {
            Issue.record("status \(model.status) is not final")
            return
        }
        #expect(backend.guestOpenCount == 1)
        #expect(backend.desktopMintCount == 0)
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
