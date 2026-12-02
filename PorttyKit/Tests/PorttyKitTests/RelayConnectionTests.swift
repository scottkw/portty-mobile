import Foundation
import Synchronization
import Testing
@testable import PorttyKit

// Behaviour ported from the Mac web client, frontend/src/lib/relayClient.ts (state machine, liveness, wake,
// paste acknowledgement). Time is a ManualClock; the Mac is a StubMacBackend or the scripted demo Mac.

final class EventLog: Sendable {
    private let store = Mutex<[RelayEvent]>([])

    func append(_ event: RelayEvent) { store.withLock { $0.append(event) } }
    var all: [RelayEvent] { store.withLock { $0 } }
    var states: [RelayState] { all.compactMap { if case .state(let state) = $0 { state } else { nil } } }
    var banner: [Bool] { all.compactMap { if case .bannerVisible(let shown) = $0 { shown } else { nil } } }
    var stillTrying: [Bool] { all.compactMap { if case .stillTrying(let shown) = $0 { shown } else { nil } } }
    var stuckCount: Int { all.filter { $0 == .stuck }.count }
    /// Terminal content events only, in arrival order.
    var wire: [RelayEvent] {
        all.filter {
            switch $0 {
            case .output, .grid, .title, .resetEmulator: true
            default: false
            }
        }
    }
}

struct Harness {
    let clock: ManualClock
    let relay: RelayConnection
    let log = EventLog()
    private let collector: Task<Void, Never>

    init(_ backend: any MacBackend, sessionID: String = "s1") {
        let clock = ManualClock()
        let relay = RelayConnection(
            backend: backend, sessionID: sessionID, clock: clock, uptime: { clock.uptime() }, random: { 0.5 }
        )
        let log = log
        self.clock = clock
        self.relay = relay
        collector = Task { for await event in relay.events { log.append(event) } }
    }

    func finish() async {
        await relay.stop()
        collector.cancel()
    }
}

/// Polls real time for something that depends on actor hops rather than on the manual clock.
func until(timeout: Duration = .seconds(3), _ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await ContinuousClock().sleep(for: .milliseconds(2))
    }
    return await condition()
}

private func isReportOnlyResize(_ frame: Data) -> Bool { frame.count == 5 && frame.first == 0x11 }

@Suite("RelayConnectionTests")
struct RelayConnectionTests {
    // MARK: Connect, events, input gating

    @Test func scriptedHappyPathOpensAfterTheOffsetMetaAndSurvivesPings() async {
        let h = Harness(ScriptedMacBackend(script: .demo), sessionID: "demo")
        #expect(await h.relay.send(input: Data("x".utf8)) == false)
        await h.relay.start()
        #expect(await h.relay.send(input: Data("x".utf8)) == false)
        #expect(await until { h.log.states.contains(.open) })
        #expect(h.log.states == [.connecting, .open])
        #expect(h.log.wire == [.grid(cols: 80, rows: 24), .output(Data("demo$ ".utf8))])
        #expect(h.log.all.contains(.terminalFont(nil)))
        await h.clock.advance(by: .seconds(30))
        #expect(h.log.states == [.connecting, .open])
        await h.finish()
    }

    @Test func outputGridAndTitleArriveInWireOrder() async {
        let frames = Frames.opening + [Frames.output("a"), Frames.grid(100, 30), Frames.meta("{}"), Data([0x03]) + Data("vim".utf8), Frames.output("b")]
        let backend = StubMacBackend([.connecting(frames: frames)])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.wire.count == 6 })
        #expect(h.log.wire == [
            .grid(cols: 80, rows: 24), .output(Data("hi".utf8)), .output(Data("a".utf8)),
            .grid(cols: 100, rows: 30), .title("vim"), .output(Data("b".utf8)),
        ])
        await h.finish()
    }

    @Test func inputAndClaimAreDroppedUntilOpenAndGoOutAsFramesAfter() async {
        let backend = StubMacBackend([StubAttempt(open: .gate)])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { await backend.openCount == 1 })
        #expect(await h.relay.send(input: Data("ls".utf8)) == false)
        #expect(await h.relay.claim(cols: 80, rows: 24) == false)
        await backend.releaseGate()
        #expect(await until { h.log.states.contains(.open) })
        let conn = await backend.connection(0)
        #expect(conn.sent.isEmpty)
        #expect(await h.relay.send(input: Data("ls\n".utf8)) == true)
        #expect(await h.relay.claim(cols: 80, rows: 24) == true)
        #expect(await until { conn.sent.count == 2 })
        #expect(conn.sent == [Data([0x10]) + Data("ls\n".utf8), ClientFrame.claimResize(cols: 80, rows: 24)])
        #expect(!conn.sent.contains(where: isReportOnlyResize))
        await h.finish()
    }

    /// F5: the Mac moves the grid to a connection's last claimed size whenever that connection types (INPT-06).
    /// After someone else takes the grid, the relay reports that grid back so later keys leave it alone. A socket
    /// that never claimed reports nothing.
    @Test func afterAClaimAGridTakenElsewhereIsReportedBackSoTypingKeepsIt() async {
        let backend = StubMacBackend([.connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.open) })
        let conn = await backend.connection(0)
        conn.push(Frames.grid(220, 50))
        #expect(await until { h.log.wire.contains(.grid(cols: 220, rows: 50)) })
        await h.clock.settle()
        #expect(conn.sent.isEmpty)
        #expect(await h.relay.claim(cols: 83, rows: 38) == true)
        conn.push(Frames.grid(83, 38))
        conn.push(Frames.grid(220, 50))
        #expect(await until { conn.sent.count == 2 })
        await h.clock.settle()
        #expect(conn.sent == [ClientFrame.claimResize(cols: 83, rows: 38), ClientFrame.reportResize(cols: 220, rows: 50)])
        await h.finish()
    }

    @Test func aReadOnlySessionSendsNothingAndRefusesPaste() async {
        var attempt = StubAttempt.connecting()
        attempt.info = .success(SessionInfo(id: "s1", name: "w", status: "running", hostname: "m", perms: "read"))
        let backend = StubMacBackend([attempt])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.open) })
        #expect(await h.relay.send(input: Data("rm -rf".utf8)) == false)
        #expect(await h.relay.claim(cols: 80, rows: 24) == false)
        #expect(await h.relay.paste(Data("x".utf8)) == .notSent)
        await h.clock.settle()
        #expect(await backend.connection(0).sent.isEmpty)
        #expect(h.log.all.contains(.sessionInfo(SessionInfo(id: "s1", name: "w", status: "running", hostname: "m", perms: "read"))))
        await h.finish()
    }

    @Test func keysTypedWhileDisconnectedNeverReachTheMacLater() async {
        let backend = StubMacBackend([.connecting(closeCode: 1012, closeReason: "service restart"), .connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.reconnecting(attempt: 0)) })
        #expect(await h.relay.send(input: Data("typed while down".utf8)) == false)
        #expect(await h.relay.claim(cols: 90, rows: 20) == false)
        await h.clock.advance(by: .seconds(1))
        #expect(await until { h.log.states.last == .open })
        await h.clock.settle()
        #expect(await backend.connection(1).sent.isEmpty)
        await h.finish()
    }

    // MARK: Per-connect capability

    @Test func eachConnectMintsItsOwnCapabilityAndFontIsFetchedOnce() async {
        let backend = StubMacBackend([.connecting(closeCode: 1012, closeReason: "service restart"), .connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.reconnecting(attempt: 0)) })
        await h.clock.advance(by: .seconds(1))
        #expect(await until { h.log.states.last == .open })
        #expect(await backend.summary == ["mint", "info cap-1", "font cap-1", "open cap-1", "mint", "info cap-2", "open cap-2"])
        #expect(await backend.resumes == [nil, 7])
        #expect(!h.log.banner.contains(true))
        await h.finish()
    }

    @Test func aFailedPluginConfigUsesTheDefaultFontAndStillOpens() async {
        var attempt = StubAttempt.connecting()
        attempt.font = .failure(.unreachable(.timeout))
        let backend = StubMacBackend([attempt])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.last == .open })
        #expect(h.log.all.contains(.terminalFont(nil)))
        #expect(await backend.summary == ["mint", "info cap-1", "font cap-1", "open cap-1"])
        await h.finish()
    }

    @Test func anEmptyCapabilityIsRetriedNotUsed() async {
        let backend = StubMacBackend([StubAttempt(mint: .empty), .connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.reconnecting(attempt: 0)) })
        #expect(await backend.summary == ["mint"])
        await h.clock.advance(by: .seconds(1))
        #expect(await until { h.log.states.last == .open })
        #expect(await backend.summary == ["mint", "mint", "info cap-2", "font cap-2", "open cap-2"])
        await h.finish()
    }

    // MARK: Resume

    @Test func theRedialResumesAfterTheOffsetMetaPlusEachLaterOutputFrame() async {
        let frames = Frames.opening + [Frames.output("bbb"), Frames.output("cc")]
        let backend = StubMacBackend([.connecting(frames: frames, closeCode: 1012, closeReason: ""), .connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.reconnecting(attempt: 0)) })
        await h.clock.advance(by: .seconds(1))
        #expect(await until { await backend.openCount == 2 })
        #expect(await backend.resumes == [nil, 7 + 4 + 3])
        await h.finish()
    }

    @Test func aMalformedMetaMakesTheNextDialAskForAFullReplay() async {
        let frames = Frames.opening + [Frames.meta("{bad")]
        let backend = StubMacBackend([.connecting(frames: frames, closeCode: 1012, closeReason: ""), .connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.reconnecting(attempt: 0)) })
        await h.clock.advance(by: .seconds(1))
        #expect(await until { await backend.openCount == 2 })
        #expect(await backend.resumes == [nil, nil])
        await h.finish()
    }

    @Test func aFullReplayOverExistingContentResetsTheScreenFirst() async {
        let first: [Data] = [Frames.fullReplay, Frames.output("x"), Frames.offset(3)]
        let second: [Data] = [Frames.fullReplay, Frames.output("y"), Frames.offset(9)]
        let backend = StubMacBackend([
            .connecting(frames: first, closeCode: 1012, closeReason: ""), .connecting(frames: second),
        ])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.reconnecting(attempt: 0)) })
        await h.clock.advance(by: .seconds(1))
        #expect(await until { h.log.wire.count == 3 })
        #expect(h.log.wire == [.output(Data("x".utf8)), .resetEmulator, .output(Data("y".utf8))])
        await h.finish()
    }

    // MARK: Final versus retry

    @Test(arguments: [
        (1000, "share stopped", FinalState.shareStopped),
        (1000, "session ended", FinalState.sessionEnded),
    ])
    func aFinalCloseEndsTheSessionWithNoMoreMints(code: Int, reason: String, final: FinalState) async {
        let backend = StubMacBackend([.connecting(closeCode: code, closeReason: reason), .connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.last == .final(final) })
        await h.clock.advance(by: .seconds(120))
        #expect(await backend.mintCount == 1)
        #expect(h.log.states.last == .final(final))
        #expect(await h.relay.send(input: Data("x".utf8)) == false)
        await h.finish()
        #expect(h.log.states.last == .final(final))
    }

    @Test(arguments: [(1000, ""), (1008, "too slow"), (1012, "service restart")])
    func anyOtherCloseReconnects(code: Int, reason: String) async {
        let backend = StubMacBackend([.connecting(closeCode: code, closeReason: reason), .connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.reconnecting(attempt: 0)) })
        await h.clock.advance(by: .seconds(1))
        #expect(await until { h.log.states.last == .open })
        #expect(await backend.mintCount == 2)
        await h.finish()
    }

    @Test(arguments: [
        (MacBackendError.otherAccount, FinalState.otherAccount),
        (.notShared, .shareStopped),
        (.handshakeRefused(status: 403, porttyMarker: true), .otherAccount),
    ])
    func aMintFailureThatMeansGoneIsFinal(error: MacBackendError, final: FinalState) async {
        let backend = StubMacBackend([.failing(error)])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.last == .final(final) })
        await h.clock.advance(by: .seconds(60))
        #expect(await backend.mintCount == 1)
        await h.finish()
    }

    /// CR-01: two refused redials in a row mean the Mac stopped its share server; the first one only retries.
    @Test func twoRefusedRedialsInARowMeanSharingWasTurnedOff() async {
        let backend = StubMacBackend([
            .connecting(closeCode: 1012, closeReason: ""), .failing(.unreachable(.refused)), .failing(.unreachable(.refused)),
        ])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.reconnecting(attempt: 0)) })
        await h.clock.advance(by: .seconds(1))
        #expect(await until { await backend.mintCount == 2 })
        #expect(await until { h.log.states.last == .reconnecting(attempt: 1) })
        await h.clock.advance(by: .seconds(2))
        #expect(await until { h.log.states.last == .final(.shareStopped) })
        #expect(await backend.mintCount == 3)
        await h.finish()
    }

    /// CR-01: a refused redial (for example a TLS close, -1200/-9816) followed by a working one reconnects.
    @Test func oneRefusedRedialThenAWorkingOneReconnects() async {
        let tlsClose = UnreachableKind.classify(NetworkErrorShape(urlErrorCode: -1200, streamErrorDomain: 3, streamErrorCode: -9816))
        let backend = StubMacBackend([
            .connecting(closeCode: 1012, closeReason: ""), .failing(.unreachable(tlsClose)), .connecting(),
        ])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.reconnecting(attempt: 0)) })
        await h.clock.advance(by: .seconds(1))
        #expect(await until { await backend.mintCount == 2 })
        #expect(await until { h.log.states.last == .reconnecting(attempt: 1) })
        await h.clock.advance(by: .seconds(2))
        #expect(await until { h.log.states.last == .open })
        #expect(!h.log.states.contains(.final(.shareStopped)))
        await h.finish()
    }

    @Test func aTimeoutRetriesWithDoublingBackoff() async {
        let backend = StubMacBackend()
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { await backend.mintCount == 1 })
        await h.clock.advance(by: .milliseconds(999))
        #expect(await backend.mintCount == 1)
        await h.clock.advance(by: .milliseconds(1))
        #expect(await until { await backend.mintCount == 2 })
        await h.clock.advance(by: .milliseconds(1999))
        #expect(await backend.mintCount == 2)
        await h.clock.advance(by: .milliseconds(1))
        #expect(await until { await backend.mintCount == 3 })
        await h.clock.advance(by: .seconds(4))
        #expect(await until { await backend.mintCount == 4 })
        #expect(h.log.states.contains(.reconnecting(attempt: 0)))
        #expect(h.log.states.contains(.reconnecting(attempt: 1)))
        #expect(h.log.states.contains(.reconnecting(attempt: 2)))
        await h.finish()
    }

    @Test func aTransportErrorOnTheStreamReconnects() async {
        let backend = StubMacBackend([.connecting(), .connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.open) })
        await backend.connection(0).fail(MacBackendError.unreachable(.connectionLost))
        #expect(await until { h.log.states.last == .reconnecting(attempt: 0) })
        await h.clock.advance(by: .seconds(1))
        #expect(await until { await backend.openCount == 2 })
        await h.finish()
    }

    /// CR-01: a reset on an open socket (lock, Wi-Fi blip) and a stale keep-alive mint that fails with -1005/54
    /// both retry; neither ends the session as Sharing was turned off.
    @Test func aStreamResetMidSessionRetriesInsteadOfEndingTheShare() async {
        let backend = StubMacBackend([.connecting(), .failing(.unreachable(UnreachableKind.classify(
            NetworkErrorShape(urlErrorCode: -1005, streamErrorDomain: 1, streamErrorCode: 54)
        ))), .connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.open) })
        await backend.connection(0).fail(MacBackendError.unreachable(.refused))
        #expect(await until { h.log.states.last == .reconnecting(attempt: 0) })
        await h.clock.advance(by: .seconds(1))
        #expect(await until { await backend.mintCount == 2 })
        #expect(await until { h.log.states.last == .reconnecting(attempt: 1) })
        await h.clock.advance(by: .seconds(2))
        #expect(await until { await backend.openCount == 2 })
        #expect(await until { h.log.states.last == .open })
        #expect(!h.log.states.contains(.final(.shareStopped)))
        await h.finish()
    }

    /// WR-06: a send that fails while the receive side is still up abandons the socket and redials at once.
    @Test func aFailedSendAbandonsTheSocketAndRedials() async {
        let backend = StubMacBackend([.connecting(), .connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.open) })
        await backend.connection(0).failSends()
        #expect(await h.relay.send(input: Data("x".utf8)) == true)
        #expect(await until { await backend.openCount == 2 })
        #expect(await backend.connection(0).isClosed)
        #expect(await until { h.log.states.last == .open })
        await h.finish()
    }

    // MARK: Backoff reset

    @Test(arguments: [(10, 2), (30, 1)])
    func backoffRestartsOnlyAfterAHealthyThirtySeconds(openSeconds: Int, nextDelay: Int) async {
        let backend = StubMacBackend([.failing(.unreachable(.timeout)), .connecting(), .connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { await backend.mintCount == 1 })
        await h.clock.advance(by: .seconds(1))
        #expect(await until { h.log.states.last == .open })
        await h.clock.advance(by: .seconds(openSeconds))
        await backend.connection(0).closeFromMac(code: 1012, reason: "")
        #expect(await until { h.log.states.last == .reconnecting(attempt: 1) || h.log.states.last == .reconnecting(attempt: 0) })
        await h.clock.advance(by: .seconds(nextDelay) - .milliseconds(1))
        #expect(await backend.mintCount == 2)
        await h.clock.advance(by: .milliseconds(1))
        #expect(await until { await backend.mintCount == 3 })
        await h.finish()
    }

    // MARK: Liveness

    @Test func pingsGoOutEveryFifteenSecondsOnceConnected() async {
        let backend = StubMacBackend([.connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.open) })
        let conn = await backend.connection(0)
        await h.clock.advance(by: .seconds(14))
        #expect(conn.sent.isEmpty)
        await h.clock.advance(by: .seconds(1))
        #expect(await until { conn.sent == [ClientFrame.ping] })
        await h.clock.advance(by: .seconds(15))
        #expect(await until { conn.sent.count == 2 })
        await h.finish()
    }

    @Test func aHostThatNeverPongsIsNeverDeclaredDead() async {
        let backend = StubMacBackend([.connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.open) })
        await h.clock.advance(by: .seconds(120))
        #expect(await backend.openCount == 1)
        #expect(h.log.states == [.connecting, .open])
        await h.finish()
    }

    @Test func aSilentSocketAfterAPongGetsAProbeThenIsRedialledAtOnce() async {
        let backend = StubMacBackend([.connecting(), .connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.open) })
        let conn = await backend.connection(0)
        await h.clock.advance(by: .seconds(15))
        #expect(await until { conn.sent.count == 1 })
        conn.push(Frames.pong)
        await h.clock.settle()
        // Last frame was at 15 s: 40 s of silence is not yet over at 55 s.
        await h.clock.advance(by: .seconds(40))
        #expect(await until { conn.sent.filter { $0 == ClientFrame.ping }.count == 3 })
        await h.clock.advance(by: .seconds(1))
        #expect(await until { conn.sent.filter { $0 == ClientFrame.ping }.count == 4 })
        await h.clock.advance(by: .seconds(4))
        #expect(await backend.openCount == 1)
        await h.clock.advance(by: .seconds(1))
        #expect(await until { await backend.openCount == 2 })
        #expect(conn.isClosed)
        #expect(await backend.mintCount == 2)
        await h.finish()
    }

    @Test func aHostFrameClearsAnOutstandingProbe() async {
        let backend = StubMacBackend([.connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.open) })
        let conn = await backend.connection(0)
        await h.clock.advance(by: .seconds(15))
        #expect(await until { conn.sent.count == 1 })
        conn.push(Frames.pong)
        await h.clock.settle()
        await h.clock.advance(by: .seconds(41))
        conn.push(Frames.pong)
        await h.clock.settle()
        await h.clock.advance(by: .seconds(10))
        #expect(await backend.openCount == 1)
        await h.finish()
    }

    @Test func aDialWithNoHostFrameWithinFifteenSecondsIsDroppedAndTwoInARowAreStuck() async {
        let silent = StubAttempt.connecting(frames: [])
        let backend = StubMacBackend([silent, silent, .connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { await backend.openCount == 1 })
        await h.clock.advance(by: .seconds(14))
        #expect(await backend.openCount == 1)
        await h.clock.advance(by: .seconds(1))
        #expect(await until { await backend.connection(0).isClosed })
        #expect(h.log.stuckCount == 0)
        await h.clock.advance(by: .seconds(1))
        #expect(await until { await backend.openCount == 2 })
        await h.clock.advance(by: .seconds(15))
        #expect(await until { h.log.stuckCount == 1 })
        await h.clock.advance(by: .seconds(2))
        #expect(await until { h.log.states.last == .open })
        #expect(h.log.stuckCount == 1)
        await h.finish()
    }

    // MARK: Banner

    @Test func theBannerShowsAfterThreeSecondsAndStillTryingAfterTwenty() async {
        let backend = StubMacBackend(Array(repeating: .failing(.unreachable(.timeout)), count: 5) + [.connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { await backend.mintCount == 1 })
        await h.clock.advance(by: .milliseconds(2900))
        #expect(h.log.banner.isEmpty)
        await h.clock.advance(by: .milliseconds(100))
        #expect(await until { h.log.banner == [true] })
        #expect(h.log.stillTrying.isEmpty)
        await h.clock.advance(by: .seconds(17))
        #expect(await until { h.log.stillTrying == [true] })
        // Attempts at 0, 1, 3, 7, 15 s fail; the sixth, at 31 s, connects.
        await h.clock.advance(by: .seconds(11))
        #expect(await until { h.log.states.last == .open })
        #expect(await until { h.log.banner == [true, false] && h.log.stillTrying == [true, false] })
        await h.finish()
    }

    // MARK: Wake

    @Test func foregroundCutsAPendingBackoffShort() async {
        let backend = StubMacBackend(Array(repeating: .failing(.unreachable(.timeout)), count: 5) + [.connecting()])
        let h = Harness(backend)
        await h.relay.start()
        await h.clock.advance(by: .seconds(15))
        #expect(await until { await backend.mintCount == 5 })
        await h.relay.wake(.foreground)
        #expect(await until { h.log.states.last == .open })
        #expect(await backend.mintCount == 6)
        await h.finish()
    }

    @Test func networkChangeResetsTheBackoffAndIsRateLimited() async {
        let backend = StubMacBackend()
        let h = Harness(backend)
        await h.relay.start()
        await h.clock.advance(by: .seconds(15))
        #expect(await until { await backend.mintCount == 5 })
        await h.relay.wake(.network)
        #expect(await until { await backend.mintCount == 6 })
        // A second change less than 5 s later is ignored, and the wait that follows is the first step: 1 s.
        await h.relay.wake(.network)
        await h.clock.settle()
        #expect(await backend.mintCount == 6)
        await h.clock.advance(by: .seconds(5))
        #expect(await backend.mintCount == 8)
        await h.relay.wake(.network)
        #expect(await until { await backend.mintCount == 9 })
        await h.finish()
    }

    @Test func aTickGapOverFiveSecondsCountsAsAWake() async {
        let backend = StubMacBackend()
        let h = Harness(backend)
        await h.relay.start()
        await h.clock.advance(by: .seconds(7))
        #expect(await until { await backend.mintCount == 4 })
        // The wait runs until 15 s; the device slept through 6 s, so the next tick sees a gap.
        await h.clock.jump(by: .seconds(6))
        #expect(await until { await backend.mintCount == 5 })
        await h.finish()
    }

    @Test func aWakeWhileOpenSendsAProbePing() async {
        let backend = StubMacBackend([.connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.open) })
        let conn = await backend.connection(0)
        await h.relay.wake(.foreground)
        #expect(await until { conn.sent == [ClientFrame.ping] })
        await h.finish()
    }

    @Test func wakesAndRestartsDuringAnInFlightDialNeverOpenASecondConnection() async {
        let backend = StubMacBackend([StubAttempt(open: .gate), .connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { await backend.openCount == 1 })
        await h.relay.wake(.foreground)
        await h.relay.wake(.network)
        await h.relay.start()
        await h.relay.start()
        await h.clock.settle()
        #expect(await backend.openCount == 1)
        #expect(await backend.mintCount == 1)
        await backend.releaseGate()
        #expect(await until { h.log.states.contains(.open) })
        await backend.connection(0).closeFromMac(code: 1012, reason: "")
        await h.relay.wake(.foreground)
        await h.clock.advance(by: .seconds(2))
        #expect(await until { await backend.openCount == 2 })
        #expect(backend.gauge.most == 1)
        await h.finish()
    }

    // MARK: Paste

    @Test func aLongPasteGoesOutInBoundedFramesAndIsAckedByThePong() async {
        let backend = StubMacBackend([.connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.open) })
        let conn = await backend.connection(0)
        let text = Data(String(repeating: "é€😀", count: 4445).utf8.prefix(40_000))
        let outcome = Task { await h.relay.paste(text) }
        #expect(await until { conn.sent.count == 3 })
        let inputs = conn.sent.filter { $0.first == 0x10 }
        #expect(inputs.count == 2)
        #expect(inputs.allSatisfy { $0.count - 1 <= ClientFrame.maxInputPayload })
        #expect(inputs.reduce(Data()) { $0 + $1.dropFirst() } == text)
        #expect(conn.sent.last == ClientFrame.ping)
        conn.push(Frames.pong)
        #expect(await outcome.value == .delivered)
        #expect(!conn.sent.contains(where: isReportOnlyResize))
        await h.finish()
    }

    @Test func aPasteCutShortByAClosedSocketIsReportedAndNeverResent() async {
        let backend = StubMacBackend([.connecting(), .connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.open) })
        let conn = await backend.connection(0)
        let outcome = Task { await h.relay.paste(Data(repeating: 0x61, count: 40_000)) }
        #expect(await until { conn.sent.count == 3 })
        conn.closeFromMac(code: 1012, reason: "service restart")
        #expect(await outcome.value == .mayBeIncomplete)
        await h.clock.advance(by: .seconds(1))
        #expect(await until { h.log.states.last == .open })
        await h.clock.settle()
        #expect(await backend.connection(1).sent.isEmpty)
        await h.finish()
    }

    @Test func aSmallPasteIsAckedToo() async {
        let backend = StubMacBackend([.connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.open) })
        let conn = await backend.connection(0)
        let outcome = Task { await h.relay.paste(Data("ls\n".utf8)) }
        #expect(await until { conn.sent.count == 2 })
        conn.push(Frames.pong)
        #expect(await outcome.value == .delivered)
        #expect(await h.relay.paste(Data()) == .delivered)
        await h.finish()
    }

    /// WR-07: a host that never answers the paste's ping releases the paste after `ping + probeGrace`.
    @Test func anUnansweredPasteIsReleasedAsMaybeIncomplete() async {
        let backend = StubMacBackend([.connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.open) })
        let conn = await backend.connection(0)
        let outcome = Task { await h.relay.paste(Data("ls\n".utf8)) }
        #expect(await until { conn.sent.count == 2 })
        await h.clock.advance(by: ReconnectPolicy.ping + ReconnectPolicy.probeGrace)
        #expect(await outcome.value == .mayBeIncomplete)
        #expect(await h.relay.send(input: Data("x".utf8)) == true)
        await h.finish()
    }

    // MARK: Stop and start

    @Test func stopClosesTheSocketWithNoRedialAndStartResumes() async {
        let backend = StubMacBackend([.connecting(), .connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { h.log.states.contains(.open) })
        await h.relay.stop()
        #expect(await backend.connection(0).isClosed)
        #expect(h.log.states.last == .stopped)
        await h.clock.advance(by: .seconds(60))
        #expect(await backend.mintCount == 1)
        #expect(await h.relay.send(input: Data("x".utf8)) == false)
        await h.relay.start()
        #expect(await until { await backend.openCount == 2 })
        #expect(await backend.resumes == [nil, 7])
        #expect(await backend.summary.filter { $0.hasPrefix("mint") }.count == 2)
        await h.finish()
    }

    /// WR-01: going back and reopening the same session while the old stop is still unwinding must not drop the
    /// start and leave a stopped relay under a live screen.
    @Test func aStartDuringAnUnwindingStopRunsOnceTheStopFinishes() async {
        let backend = StubMacBackend([StubAttempt(open: .gate), .connecting()])
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { await backend.openCount == 1 })
        let stopping = Task { await h.relay.stop() }
        #expect(await until { await h.relay.stopping })
        await h.relay.start()
        await backend.releaseGate()
        await stopping.value
        #expect(await until { await backend.openCount == 2 })
        #expect(await until { h.log.states.last == .open })
        #expect(backend.gauge.most == 1)
        await h.finish()
    }

    @Test func stopDuringABackoffWaitEndsWithoutAnotherMint() async {
        let backend = StubMacBackend()
        let h = Harness(backend)
        await h.relay.start()
        #expect(await until { await backend.mintCount == 1 })
        await h.relay.stop()
        await h.clock.advance(by: .seconds(60))
        #expect(await backend.mintCount == 1)
        #expect(h.log.states.last == .stopped)
        await h.finish()
    }
}
