import Foundation
import Synchronization
import Testing
@testable import PorttyKit

// Bridge contract v1 (DesktopViewer/src/bridge/bridge.ts) and the native signalling relay. The relay never parses
// frames, so it uses the vendored mac-v2.0.1 fixtures only; the mac-v2.0.0 signal fixtures stay covered by
// SignalFixtureTests (CONTEXT D-26 reconciliation).

private let cap = "SCRIPTED-DESKTOP-CAP-91c2"

/// The server-direction lines of mac-v2.0.1/signal-v1.jsonl, as wire text.
private func macFrames() throws -> [String] {
    let text = String(decoding: try Fixtures.data("mac-v2.0.1", "signal-v1.jsonl"), as: UTF8.self)
    return try text.split(separator: "\n").compactMap { raw in
        let line = try #require(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        guard line["dir"] as? String == "server", line["valid"] as? Bool == true,
              let wire = line["wire"] as? [String: Any], wire["close"] == nil
        else { return nil }
        return String(decoding: try JSONSerialization.data(withJSONObject: wire), as: UTF8.self)
    }
}

private func script(desktop: [ScriptStep], failures: [MacBackendError] = [], mintDelays: [Duration] = []) -> MacScript {
    MacScript(
        probe: MacProbe(sessions: [], desktopAlways: true),
        sessionCaps: [:],
        desktopCap: cap,
        terminal: [],
        desktop: desktop,
        desktopOpenFailures: failures,
        desktopMintDelays: mintDelays
    )
}

/// A socket whose events the test feeds and whose close does nothing, so an old connection can still speak after the
/// relay has moved on (ScriptedConnection cannot hold a close back).
private final class HeldConnection: WireConnection {
    let events: AsyncThrowingStream<WireEvent, Error>
    let feed: AsyncThrowingStream<WireEvent, Error>.Continuation
    init() { (events, feed) = AsyncThrowingStream.makeStream() }
    func send(_ message: WireMessage) async throws {}
    func close() async {}
}

/// Hands out the given connections in order, one per desktop open.
private final class HandOutBackend: MacBackend {
    private let connections: [HeldConnection]
    private let index = Mutex(0)
    init(_ connections: [HeldConnection]) { self.connections = connections }
    func probe() async throws -> MacProbe { throw MacBackendError.unsupported("probe") }
    func mintSessionCap(sessionID: String) async throws -> Capability { throw MacBackendError.unsupported("mintSessionCap") }
    func mintDesktopCap() async throws -> Capability { Capability(token: cap) }
    func openTerminal(sessionID: String, cap: Capability, resume: UInt64?) async throws -> any WireConnection {
        throw MacBackendError.unsupported("openTerminal")
    }
    func openDesktopSignal(cap: Capability) async throws -> any WireConnection {
        connections[index.withLock { i in defer { i += 1 }; return i }]
    }
}

final class OutboundLog: Sendable {
    private let store = Mutex<[ViewerOutbound]>([])
    func append(_ event: ViewerOutbound) { store.withLock { $0.append(event) } }
    var all: [ViewerOutbound] { store.withLock { $0 } }
}

private struct RelayHarness {
    let relay: DesktopSignalRelay
    let log = OutboundLog()
    private let collector: Task<Void, Never>

    init(_ backend: any MacBackend) {
        let relay = DesktopSignalRelay(backend: backend)
        let log = log
        self.relay = relay
        collector = Task { for await event in relay.events { log.append(event) } }
    }

    func waitFor(_ count: Int) async -> Bool { await until { log.all.count >= count } }
    func cancel() { collector.cancel() }
}

@Suite("ViewerBridgeTests")
struct ViewerBridgeTests {
    // MARK: Codec

    @Test(arguments: [
        (#"{"v":1,"t":"ready"}"#, ViewerInbound.ready),
        (#"{"v":1,"t":"signal.open","n":3}"#, .signalOpen(n: 3)),
        (#"{"v":1,"t":"signal.send","n":3,"frame":"{\"type\":\"hello\",\"v\":1}"}"#, .signalSend(n: 3, frame: #"{"type":"hello","v":1}"#)),
        (#"{"v":1,"t":"signal.close","n":3,"code":1000}"#, .signalClose(n: 3, code: 1000)),
        (#"{"v":1,"t":"check"}"#, .check),
        (#"{"v":1,"t":"beforeRedial"}"#, .beforeRedial),
        (#"{"v":1,"t":"event","e":"picture","d":{"on":true}}"#, .event(name: "picture", json: #"{"on":true}"#)),
    ])
    func inboundDecodes(text: String, expected: ViewerInbound) throws {
        #expect(try ViewerInbound.decode(text) == expected)
    }

    @Test(arguments: [
        (#"{"v":2,"t":"ready","secret":"PAYLOAD-MARK"}"#, ViewerBridgeError.version),
        (#"{"v":true,"t":"ready","secret":"PAYLOAD-MARK"}"#, .version),
        (#"{"v":1,"t":"teleport","secret":"PAYLOAD-MARK"}"#, .unknownType),
        (#"{"v":1,"t":"signal.open","n":1.5,"secret":"PAYLOAD-MARK"}"#, .malformed),
        (#"{"v":1,"t":"signal.send","n":1,"secret":"PAYLOAD-MARK"}"#, .malformed),
        ("PAYLOAD-MARK not json", .malformed),
    ])
    func inboundRejectsWithoutEchoingInput(text: String, expected: ViewerBridgeError) {
        do {
            _ = try ViewerInbound.decode(text)
            Issue.record("decoded \(expected) case")
        } catch {
            #expect(error == expected)
            #expect(!String(describing: error).contains("PAYLOAD-MARK"))
            #expect(!String(reflecting: error).contains("PAYLOAD-MARK"))
        }
    }

    /// Kept out of the parameterized test so the 8 MiB argument is not printed in the test name.
    @Test func inboundOverEightMiBIsTooLarge() {
        let text = #"{"v":1,"t":"signal.send","n":1,"frame":""# + String(repeating: "PAYLOAD-MARK", count: 700_000) + #""}"#
        #expect(throws: ViewerBridgeError.tooLarge) { try ViewerInbound.decode(text) }
    }

    /// The page's createInbox reads v, t, k, n, text and code; the page's init handler reads c and debug.
    @Test func outboundEncodesThePageContract() throws {
        func object(_ message: ViewerOutbound) throws -> NSDictionary {
            try #require(try JSONSerialization.jsonObject(with: Data(message.encode().utf8)) as? NSDictionary)
        }
        #expect(try object(.signalOpened(n: 2)) == ["v": 1, "t": "signal", "k": "opened", "n": 2])
        let frame = #"{"type":"hello","v":1,"x":"a/b \"q\""}"#
        #expect(try object(.signalFrame(n: 2, text: frame)) == ["v": 1, "t": "signal", "k": "frame", "n": 2, "text": frame])
        #expect(try object(.signalClosed(n: 2, code: 4401)) == ["v": 1, "t": "signal", "k": "close", "n": 2, "code": 4401])
        #expect(try object(.command(name: "init", json: #"{"debug":true,"t":"ignored"}"#)) == ["v": 1, "t": "cmd", "c": "init", "debug": true])
    }

    // MARK: Relay

    @Test func openRelaysTheMacsFramesUntouched() async throws {
        let frames = try macFrames()
        #expect(frames.count >= 3)
        let h = RelayHarness(ScriptedMacBackend(script: script(desktop: frames.prefix(3).map { .server(.text($0)) })))
        defer { h.cancel() }
        await h.relay.open(n: 1)
        #expect(await h.waitFor(4))
        #expect(h.log.all == [.signalOpened(n: 1)] + frames.prefix(3).map { .signalFrame(n: 1, text: $0) })
        #expect(await h.relay.lastOpenFailure == nil)
    }

    @Test func pageFrameReachesTheMacByteIdentical() async throws {
        let sent = #"{"type":"hello","v":1,"caps":{"video":1,"input":1},"future":{"k":[1,2.50]}}"#
        let reply = try #require(try macFrames().first)
        let h = RelayHarness(ScriptedMacBackend(script: script(desktop: [
            .expectClient("hello verbatim", { $0 == .text(sent) }),
            .server(.text(reply)),
        ])))
        defer { h.cancel() }
        await h.relay.open(n: 1)
        await h.relay.send(n: 1, frame: sent)
        #expect(await h.waitFor(2))
        #expect(h.log.all == [.signalOpened(n: 1), .signalFrame(n: 1, text: reply)])
    }

    @Test func staleGenerationIsIgnored() async throws {
        let reply = try #require(try macFrames().first)
        // A stale send would fail the script (unscripted client message) and close the stream.
        let h = RelayHarness(ScriptedMacBackend(script: script(desktop: [
            .expectClient("current generation", { $0 == .text("fresh") }),
            .server(.text(reply)),
        ])))
        defer { h.cancel() }
        await h.relay.open(n: 2)
        await h.relay.send(n: 1, frame: "stale")
        await h.relay.close(n: 1, code: 1000)
        await h.relay.send(n: 2, frame: "fresh")
        #expect(await h.waitFor(2))
        #expect(h.log.all == [.signalOpened(n: 2), .signalFrame(n: 2, text: reply)])
    }

    @Test func binaryIsDroppedAndMacCloseIsReported() async throws {
        let reply = try #require(try macFrames().first)
        let h = RelayHarness(ScriptedMacBackend(script: script(desktop: [
            .server(.binary(Data([0x01, 0x02]))),
            .server(.text(reply)),
            .close(code: 4433, reason: "share ended"),
        ])))
        defer { h.cancel() }
        await h.relay.open(n: 5)
        #expect(await h.waitFor(3))
        #expect(h.log.all == [.signalOpened(n: 5), .signalFrame(n: 5, text: reply), .signalClosed(n: 5, code: 4433)])
    }

    @Test func pageCloseEndsTheGenerationQuietly() async throws {
        let h = RelayHarness(ScriptedMacBackend(script: script(desktop: [])))
        defer { h.cancel() }
        await h.relay.open(n: 1)
        await h.relay.close(n: 1, code: 1000)
        await h.relay.send(n: 1, frame: "after close")
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.log.all == [.signalOpened(n: 1)])
    }

    @Test func desktopOffFailsTheOpen() async {
        var off = script(desktop: [])
        off.desktopCap = nil
        let h = RelayHarness(ScriptedMacBackend(script: off))
        defer { h.cancel() }
        await h.relay.open(n: 1)
        #expect(await h.waitFor(1))
        #expect(h.log.all == [.signalClosed(n: 1, code: 1006)])
        #expect(await h.relay.lastOpenFailure == .desktopOff)
    }

    /// T-03-01: the capability never reaches an event, a failure description or an encoded page message.
    @Test func capNeverLeaves() async throws {
        let frames = try macFrames()
        let ok = RelayHarness(ScriptedMacBackend(script: script(desktop: frames.prefix(2).map { .server(.text($0)) } + [.close(code: 4401, reason: "token")])))
        defer { ok.cancel() }
        await ok.relay.open(n: 1)
        #expect(await ok.waitFor(4))

        let refused = RelayHarness(ScriptedMacBackend(script: script(desktop: [], failures: [
            .handshakeRefused(status: 401, porttyMarker: true), .handshakeRefused(status: 401, porttyMarker: true),
        ])))
        defer { refused.cancel() }
        await refused.relay.open(n: 1)
        #expect(await refused.waitFor(1))
        let failure = try #require(await refused.relay.lastOpenFailure)

        let texts = (ok.log.all + refused.log.all).flatMap { [String(describing: $0), String(reflecting: $0), $0.encode()] }
            + [String(describing: failure), String(reflecting: failure)]
        #expect(!texts.isEmpty)
        for text in texts { #expect(!text.contains(cap)) }
    }

    // MARK: Opens in flight (WR-03, WR-04, IN-01)

    @Test func aSlowOpenDoesNotHoldUpTheNextGeneration() async {
        let backend = ScriptedMacBackend(script: script(desktop: [], mintDelays: [.seconds(30)]))
        let h = RelayHarness(backend)
        defer { h.cancel() }
        await h.relay.start(n: 1)
        // The first attempt holds the slow mint before the second starts (mint delays go by call order).
        #expect(await until { backend.desktopMintCount == 1 })
        await h.relay.start(n: 2)
        #expect(await until(timeout: .seconds(2)) { h.log.all.count >= 1 })
        #expect(h.log.all == [.signalOpened(n: 2)])
        // The cancelled first attempt never reached the socket.
        #expect(backend.desktopOpenCount == 1)
    }

    @Test func closeAllEndsAnOpenStillInFlight() async throws {
        let backend = ScriptedMacBackend(script: script(desktop: [], mintDelays: [.milliseconds(300)]))
        let h = RelayHarness(backend)
        defer { h.cancel() }
        await h.relay.start(n: 1)
        await h.relay.closeAll()
        try await Task.sleep(for: .milliseconds(600))
        #expect(h.log.all.isEmpty)
        #expect(backend.desktopOpenCount == backend.desktopCloseCount)
    }

    @Test func closeAllClosesTheOpenSocketAndLaterOpensStillWork() async {
        let backend = ScriptedMacBackend(script: script(desktop: []))
        let h = RelayHarness(backend)
        defer { h.cancel() }
        await h.relay.open(n: 1)
        await h.relay.closeAll()
        #expect(await until { backend.desktopCloseCount == 1 })
        await h.relay.open(n: 2)
        #expect(await h.waitFor(2))
        #expect(h.log.all == [.signalOpened(n: 1), .signalOpened(n: 2)])
    }

    @Test func aReopenedGenerationIgnoresTheOldSocket() async throws {
        let a = HeldConnection(), b = HeldConnection()
        let h = RelayHarness(HandOutBackend([a, b]))
        defer { h.cancel() }
        await h.relay.open(n: 1)
        await h.relay.open(n: 1) // a reloaded page counts from 1 again
        a.feed.yield(.message(.text("leftover")))
        a.feed.yield(.closed(code: 1006, reason: ""))
        try await Task.sleep(for: .milliseconds(100))
        #expect(h.log.all == [.signalOpened(n: 1), .signalOpened(n: 1)])
    }

    /// RESEARCH Pitfall 4: an old socket's late 4434, arriving after a newer generation opened, never surfaces as the
    /// newer generation's close. What the old socket said before is tagged with its own generation.
    @Test func aSupersededSocketsLateCloseNeverCarriesTheNewGeneration() async throws {
        let a = HeldConnection(), b = HeldConnection()
        let h = RelayHarness(HandOutBackend([a, b]))
        defer { h.cancel() }
        await h.relay.open(n: 1)
        a.feed.yield(.message(.text("first")))
        #expect(await h.waitFor(2))
        await h.relay.open(n: 2)
        a.feed.yield(.closed(code: 4434, reason: "replaced"))
        try await Task.sleep(for: .milliseconds(100))
        #expect(h.log.all == [.signalOpened(n: 1), .signalFrame(n: 1, text: "first"), .signalOpened(n: 2)])
        #expect(!h.log.all.contains(.signalClosed(n: 2, code: 4434)))
    }

    // MARK: Re-mint once (CONTEXT D-06, T-03-43)

    private static let refused401 = MacBackendError.handshakeRefused(status: 401, porttyMarker: true)

    @Test func remintsOnceOn401() async {
        let backend = ScriptedMacBackend(script: script(desktop: [], failures: [Self.refused401]))
        let h = RelayHarness(backend)
        defer { h.cancel() }
        await h.relay.open(n: 1)
        #expect(await h.waitFor(1))
        #expect(h.log.all == [.signalOpened(n: 1)])
        #expect(backend.desktopOpenCount == 2)
        #expect(await h.relay.lastOpenFailure == nil)
    }

    @Test func stopsAfterSecond401() async {
        let backend = ScriptedMacBackend(script: script(desktop: [], failures: [Self.refused401, Self.refused401]))
        let h = RelayHarness(backend)
        defer { h.cancel() }
        await h.relay.open(n: 1)
        #expect(await h.waitFor(1))
        #expect(h.log.all == [.signalClosed(n: 1, code: 1006)])
        #expect(backend.desktopOpenCount == 2)
        #expect(await h.relay.lastOpenFailure == Self.refused401)
    }

    @Test(arguments: [
        MacBackendError.handshakeRefused(status: 403, porttyMarker: true),
        .handshakeRefused(status: 410, porttyMarker: false),
        .handshakeRefused(status: nil, porttyMarker: false),
        .unreachable(.timeout),
    ])
    func noRetryOtherRefusals(failure: MacBackendError) async {
        let backend = ScriptedMacBackend(script: script(desktop: [], failures: [failure]))
        let h = RelayHarness(backend)
        defer { h.cancel() }
        await h.relay.open(n: 1)
        #expect(await h.waitFor(1))
        #expect(h.log.all == [.signalClosed(n: 1, code: 1006)])
        #expect(backend.desktopOpenCount == 1)
        #expect(await h.relay.lastOpenFailure == failure)
    }
}
