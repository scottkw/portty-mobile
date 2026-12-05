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

    @Test func admissionAfterAnEndingChangesNothing() {
        var p = Self.policy(.waiting)
        _ = p.relayClosed(n: 1, code: 4431, reason: "", tailscaleUp: true)
        p.admission(.admitted)
        #expect(p.phase == .waiting)
        #expect(p.ended == .admitTimeout)
    }
}
