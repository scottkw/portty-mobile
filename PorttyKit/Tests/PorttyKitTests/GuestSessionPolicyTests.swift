import Testing
@testable import PorttyKit

/// The guest connection's rules (GUEST-03, CONTEXT D-14 to D-16, RESEARCH Q4 and Pitfall 4), input by input.
@Suite("GuestSessionPolicyTests")
struct GuestSessionPolicyTests {
    /// A policy whose generation 1 opened, in `phase`.
    static func policy(_ phase: GuestConnectionPhase = .connecting) -> GuestSessionPolicy {
        var p = GuestSessionPolicy()
        p.opened(n: 1)
        switch phase {
        case .connecting: break
        case .waiting: p.admission(.waiting)
        case .admitted: p.admission(.admitted)
        }
        return p
    }

    @Test func finalCloseEndsOnceWithOneAnnouncement() {
        var p = Self.policy(.waiting)
        #expect(p.relayClosed(n: 1, code: 4430, reason: "denied", tailscaleUp: true) == [.suspendPage, .announce(.denied)])
        #expect(p.ended == .denied)
        // The page's own guest_final for the same close, and a second close, change nothing.
        #expect(p.pageFinal(reason: "denied") == [])
        #expect(p.relayClosed(n: 1, code: 4430, reason: "", tailscaleUp: true) == [])
        #expect(p.beforeRedial(tailscaleUp: true).verdict == "stop")
        #expect(p.ended == .denied)
    }

    @Test func pageFinalAloneEnds() {
        var p = Self.policy(.admitted)
        #expect(p.pageFinal(reason: "replaced") == [.suspendPage, .announce(.replaced)])
        #expect(p.pageFinal(reason: "bogus") == [])
        #expect(p.ended == .replaced)
    }

    @Test(arguments: [
        (MacBackendError.handshakeRefused(status: 401, porttyMarker: true), GuestEnd.linkInvalid),
        (.handshakeRefused(status: 410, porttyMarker: false), .linkInvalid),
        (.handshakeRefused(status: 403, porttyMarker: true), .deviceNotAllowed),
        (.handshakeRefused(status: 429, porttyMarker: true), .tooManyViewers),
        (.unreachable(.offline), .unreachable(tailscaleOff: true)),
    ])
    func openFailureWithAnAnswerEnds(error: MacBackendError, expected: GuestEnd) {
        var p = GuestSessionPolicy()
        #expect(p.openFailed(error, tailscaleUp: false) == [.suspendPage, .announce(expected)])
        #expect(p.ended == expected)
    }

    @Test(arguments: [
        (GuestCheckResult.linkInvalid(status: 401), GuestEnd?.some(.linkInvalid)),
        (.refused, .deviceNotAllowed),
        (.full, .tooManyViewers),
        (.ok, nil),
        (.other(status: 500), nil),
    ])
    func refusalWithoutStatusAsksTheCheck(result: GuestCheckResult, expected: GuestEnd?) {
        var p = GuestSessionPolicy()
        #expect(p.openFailed(.handshakeRefused(status: nil, porttyMarker: false), tailscaleUp: true) == [.askCheck])
        #expect(p.ended == nil)
        let actions = p.checkResult(result)
        #expect(p.ended == expected)
        #expect(actions == (expected.map { [.suspendPage, .announce($0)] } ?? []))
    }

    @Test func checkWithNoAnswerLeavesItToBeforeRedial() {
        var p = GuestSessionPolicy()
        #expect(p.checkResult(nil) == [])
        let answer = p.beforeRedial(tailscaleUp: true)
        #expect(answer.verdict == "stop")
        #expect(answer.actions == [.suspendPage, .announce(.unreachable(tailscaleOff: false))])
    }

    @Test func noFailureRecordedDoesNothing() {
        var p = Self.policy(.admitted)
        #expect(p.openFailed(nil, tailscaleUp: true) == [])
        #expect(p.ended == nil)
    }

    @Test func admittedRedialThatCannotReachYetKeepsGoing() {
        var p = Self.policy(.admitted)
        #expect(p.openFailed(.unreachable(.timeout), tailscaleUp: true) == [])
        #expect(p.beforeRedial(tailscaleUp: true).verdict == "go")
        // A real refusal still ends it.
        #expect(p.openFailed(.handshakeRefused(status: 410, porttyMarker: false), tailscaleUp: true)
            == [.suspendPage, .announce(.linkInvalid)])
    }

    // MARK: Stale generations (RESEARCH Pitfall 4)

    @Test func aSupersededSocketsCloseChangesNothing() {
        var p = GuestSessionPolicy()
        p.opened(n: 1)
        p.admission(.admitted)
        p.opened(n: 2)
        #expect(p.relayClosed(n: 1, code: 4434, reason: "replaced", tailscaleUp: true) == [])
        #expect(p.ended == nil)
        #expect(p.relayClosed(n: 2, code: 4434, reason: "replaced", tailscaleUp: true) == [.suspendPage, .announce(.replaced)])
        #expect(p.ended == .replaced)
    }

    @Test func aCloseFromAnOpenThatNeverOpenedIsLeftToTheCheck() {
        var p = Self.policy(.admitted)
        // Generation 2's open failed: its 1006 is not the live socket's.
        #expect(p.relayClosed(n: 2, code: 1006, reason: "", tailscaleUp: true) == [])
        #expect(p.ended == nil)
    }

    // MARK: Redial rules (CONTEXT D-16, RESEARCH Q4)

    @Test func anAdmittedBlipRedialsThroughThePagesBackoff() {
        var p = Self.policy(.admitted)
        #expect(p.relayClosed(n: 1, code: 1006, reason: "", tailscaleUp: true) == [])
        #expect(p.beforeRedial(tailscaleUp: true) == ("go", []))
        #expect(p.beforeRedial(tailscaleUp: true) == ("go", []))
        p.opened(n: 2)
        p.admission(.admitted)
        #expect(p.ended == nil)
    }

    @Test func waitingNeverRedials() {
        var p = Self.policy(.waiting)
        let answer = p.beforeRedial(tailscaleUp: true)
        #expect(answer.verdict == "stop")
        #expect(answer.actions == [.suspendPage, .announce(.lostWhileWaiting)])
        #expect(p.ended == .lostWhileWaiting)
    }

    @Test func endedNeverRedials() {
        var p = Self.policy(.admitted)
        _ = p.relayClosed(n: 1, code: 4433, reason: "", tailscaleUp: true)
        #expect(p.beforeRedial(tailscaleUp: true) == ("stop", []))
    }

    @Test func inactiveNeverRedials() {
        var p = Self.policy(.admitted)
        _ = p.sceneBackgrounded()
        #expect(p.beforeRedial(tailscaleUp: true) == ("stop", []))
        #expect(p.ended == .backgrounded)
    }

    // MARK: Background and Reconnect (CONTEXT D-16)

    @Test func backgroundEndsAndOnlyReconnectStartsOneConnection() {
        var p = Self.policy(.admitted)
        #expect(p.sceneBackgrounded() == [.suspendPage, .closeRelay])
        #expect(p.ended == .backgrounded)
        #expect(p.sceneBackgrounded() == [])
        #expect(p.sceneActive() == [])
        #expect(p.ended == .backgrounded)
        #expect(p.reconnect() == [.resumePage])
        #expect(p.ended == nil)
        #expect(p.phase == .connecting)
        #expect(p.generation == nil)
        // A second tap while that connection starts starts nothing.
        #expect(p.reconnect() == [])
    }

    @Test func backgroundKeepsAnEarlierEnding() {
        var p = Self.policy(.waiting)
        _ = p.relayClosed(n: 1, code: 4430, reason: "", tailscaleUp: true)
        #expect(p.sceneBackgrounded() == [])
        #expect(p.ended == .denied)
    }

    @Test func reconnectAfterAnEndingStartsOne() {
        var p = Self.policy(.waiting)
        _ = p.relayClosed(n: 1, code: 4431, reason: "", tailscaleUp: true)
        #expect(p.reconnect() == [.resumePage])
        #expect(p.reconnect() == [])
    }

    @Test func admissionAfterAnEndingChangesNothing() {
        var p = Self.policy(.waiting)
        _ = p.relayClosed(n: 1, code: 4431, reason: "", tailscaleUp: true)
        p.admission(.admitted)
        #expect(p.phase == .waiting)
        #expect(p.ended == .admitTimeout)
    }
}
