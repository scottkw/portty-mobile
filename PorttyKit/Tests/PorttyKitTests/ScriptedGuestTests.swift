import Foundation
import Testing
@testable import PorttyKit

/// The scripted share server (CONTEXT D-14 counterpart) and the relay's guest mode. Plan 05-04 adds scenarios; the
/// parity row covers each one automatically.
@Suite("ScriptedGuestTests")
struct ScriptedGuestTests {
    static let link = try! GuestLink.parse("https://my-mac.tailnet.ts.net:7444/desktop/guest/?cap=PLANTED-GUEST-TOKEN-41b7").get()

    static func wire(_ name: String) throws -> NSDictionary {
        let text = String(decoding: try Fixtures.data("mac-v2.0.1", "signal-guest-v1.jsonl"), as: UTF8.self)
        for line in text.split(separator: "\n") {
            let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            if object["name"] as? String == name { return try #require(object["wire"] as? NSDictionary) }
        }
        Issue.record("no \(name) line in signal-guest-v1.jsonl")
        return [:]
    }

    static func text(_ event: WireEvent?) -> String? {
        if case .message(.text(let text))? = event { return text }
        return nil
    }

    @Test(arguments: GuestScenario.allCases)
    func everyStepEqualsItsFixtureLine(scenario: GuestScenario) throws {
        #expect(!scenario.steps.isEmpty)
        for step in scenario.steps {
            switch step {
            case .server(let fixture, let text):
                let sent = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
                #expect(sent == (try Self.wire(fixture)), "\(fixture)")
            case .close(let fixture, let code, let reason):
                #expect(["close": code, "reason": reason] as NSDictionary == (try Self.wire(fixture)), "\(fixture)")
            case .pause:
                continue
            }
        }
    }

    @Test func helloPlaysTheScenarioOnce() async throws {
        let hellos = Counter()
        let connection = ScriptedGuestConnection(steps: GuestScenario.waiting.steps, clock: ContinuousClock(), hellos: hellos)
        var events = connection.events.makeAsyncIterator()
        try await connection.send(.text(#"{"type":"hello","v":1,"caps":{"video":1,"audio":1,"input":1}}"#))
        try await connection.send(.text(#"{"type":"hello","v":1}"#))
        #expect(Self.text(try await events.next()).map { $0.contains(#""type":"hello""#) } == true)
        #expect(Self.text(try await events.next()) == #"{"type":"admission","state":"waiting"}"#)
        #expect(hellos.value == 1)
        await connection.close()
        #expect(try await events.next() == .closed(code: 1000, reason: ""))
        #expect(try await events.next() == nil)
    }

    @Test func pingGetsOnePongAndOtherClientMessagesAreIgnored() async throws {
        let connection = ScriptedGuestConnection(steps: GuestScenario.waiting.steps, clock: ContinuousClock(), hellos: Counter())
        var events = connection.events.makeAsyncIterator()
        try await connection.send(.text(#"{"type":"ping","n":7}"#))
        #expect(Self.text(try await events.next()) == #"{"type":"pong","n":7}"#)
        for ignored in [#"{"type":"offer","sdp":"v=0"}"#, #"{"type":"answer","sdp":"v=0"}"#, #"{"type":"input","x":1}"#, "not json"] {
            try await connection.send(.text(ignored))
        }
        try await connection.send(.binary(Data([0x01])))
        // The next event is the next ping's pong: nothing above answered, and the stream did not fail.
        try await connection.send(.text(#"{"type":"ping","n":8}"#))
        #expect(Self.text(try await events.next()) == #"{"type":"pong","n":8}"#)
        await connection.close()
    }

    @Test func relayInGuestModeNeverMints() async throws {
        let backend = ScriptedMacBackend(script: MacScript(
            probe: MacProbe(sessions: [], desktopAlways: true), sessionCaps: [:], desktopCap: "SCRIPTED-DESKTOP-CAP-a1",
            terminal: [], desktop: [], guest: [.waiting],
            guestOpenFailures: [.handshakeRefused(status: 401, porttyMarker: true)]))
        let relay = DesktopSignalRelay(backend: backend, mode: .guest(Self.link))
        var events = relay.events.makeAsyncIterator()

        // A guest's 401 is final for this open: stored, reported, never re-minted or reopened.
        await relay.open(n: 1)
        #expect(await relay.lastOpenFailure == .handshakeRefused(status: 401, porttyMarker: true))
        #expect(await events.next() == .signalClosed(n: 1, code: 1006))
        #expect(backend.guestOpenCount == 1)

        await relay.open(n: 2)
        #expect(await events.next() == .signalOpened(n: 2))
        #expect(await relay.lastOpenFailure == nil)
        #expect(backend.guestOpenCount == 2)
        #expect(backend.desktopMintCount == 0)
        #expect(backend.desktopOpenCount == 0)
        await relay.closeAll()
    }

    @Test func malformedAdmissionDecodesAsUnknown() throws {
        #expect(try ViewerEvent.decode(name: "admission", json: #"{"state":"waiting"}"#) == .admission(.waiting))
        #expect(try ViewerEvent.decode(name: "admission", json: #"{"state":"admitted"}"#) == .admission(.admitted))
        for json in [#"{}"#, #"{"state":"bogus"}"#, #"{"state":7}"#] {
            #expect(try ViewerEvent.decode(name: "admission", json: json) == .unknown("admission"))
        }
    }
}

@Suite("GuestLinkTests")
struct GuestLinkTests {
    static let token = "PLANTED-GUEST-TOKEN-41b7"

    @Test(arguments: ["/desktop/guest/", "/desktop/guest"])
    func acceptsTheMacsShape(path: String) throws {
        let link = try GuestLink.parse("  https://My-Mac.tailnet.ts.net:7444\(path)?cap=\(Self.token)\n").get()
        #expect(link.host == "my-mac.tailnet.ts.net")
        #expect(link.port == 7444)
        #expect(link.displayName == "my-mac")
        #expect(link.origin == "https://my-mac.tailnet.ts.net:7444")
        #expect(link.signalURL.absoluteString == "wss://my-mac.tailnet.ts.net:7444/desktop/guest/ws?cap=\(Self.token)")
        #expect(link.checkURL.absoluteString == "https://my-mac.tailnet.ts.net:7444/desktop/guest/check?cap=\(Self.token)")
        #expect(link.capability.token == Self.token)
        // Every printed form shows host and port only.
        for printed in [String(describing: link), String(reflecting: link), "\(link)", "\(Mirror(reflecting: link).children.map { $0 })"] {
            #expect(!printed.contains(Self.token))
        }
        #expect(String(describing: link) == "GuestLink(my-mac.tailnet.ts.net:7444)")
    }

    @Test(arguments: [
        ("http://my-mac.tailnet.ts.net:7444/desktop/guest/?cap=t", GuestLinkError.notHTTPS),
        ("https://my-mac.example.com:7444/desktop/guest/?cap=t", .badHost),
        ("https://tailnet.ts.net:7444/desktop/guest/?cap=t", .badHost),
        ("https://my-mac.tailnet.ts.net/desktop/guest/?cap=t", .missingPort),
        ("https://my-mac.tailnet.ts.net:7444/desktop/?cap=t", .badPath),
        ("https://my-mac.tailnet.ts.net:7444/desktop/guest/", .missingCap),
        ("https://my-mac.tailnet.ts.net:7444/desktop/guest/?cap=", .missingCap),
        ("https://my-mac.tailnet.ts.net:7444/desktop/guest/?cap=a&cap=b", .missingCap),
        ("https://user@my-mac.tailnet.ts.net:7444/desktop/guest/?cap=t", .malformed),
        ("not a link", .malformed),
    ])
    func rejects(text: String, error: GuestLinkError) {
        #expect(throws: error) { try GuestLink.parse(text).get() }
    }
}
