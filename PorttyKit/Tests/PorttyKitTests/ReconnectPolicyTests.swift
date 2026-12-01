import Foundation
import Synchronization
import Testing
@testable import PorttyKit

// Constants and rules: Mac frontend/src/lib/relayClient.ts lines 168-194 (RECONNECT, backoffDelayMs)
// and closeReasons.ts lines 40-55 (shareInfoVerdict).

@Suite("ReconnectPolicyTests")
struct ReconnectPolicyTests {
    // MARK: Backoff

    @Test(arguments: [
        (0, 0.5, 1000), (1, 0.5, 2000), (2, 0.5, 4000), (4, 0.5, 16000), (5, 0.5, 30000), (50, 0.5, 30000),
        (0, 0.0, 800), (0, 1.0, 1200), (10, 1.0, 30000), (-3, 0.5, 1000),
    ])
    func backoffMatchesTheMacFormula(attempt: Int, random: Double, milliseconds: Int) {
        #expect(ReconnectPolicy.backoff(attempt: attempt, random: random) == .milliseconds(milliseconds))
    }

    @Test func constantsAreTheMacValues() {
        #expect(ReconnectPolicy.minimum == .seconds(1))
        #expect(ReconnectPolicy.maximum == .seconds(30))
        #expect(ReconnectPolicy.jitter == 0.2)
        #expect(ReconnectPolicy.healthyReset == .seconds(30))
        #expect(ReconnectPolicy.ping == .seconds(15))
        #expect(ReconnectPolicy.dead == .seconds(40))
        #expect(ReconnectPolicy.probeGrace == .seconds(5))
        #expect(ReconnectPolicy.bannerDelay == .seconds(3))
        #expect(ReconnectPolicy.wakeGap == .seconds(5))
        #expect(ReconnectPolicy.wakeMinGap == .seconds(5))
        #expect(ReconnectPolicy.connect == .seconds(15))
        #expect(ReconnectPolicy.stillTrying == .seconds(20))
    }

    // MARK: Connect-step verdicts

    @Test(arguments: [
        (MacBackendError.otherAccount, ReconnectPolicy.Verdict.final(.otherAccount)),
        (.handshakeRefused(status: 403, porttyMarker: true), .final(.otherAccount)),
        (.handshakeRefused(status: 403, porttyMarker: false), .final(.shareStopped)),
        (.handshakeRefused(status: 401, porttyMarker: false), .final(.shareStopped)),
        (.handshakeRefused(status: 404, porttyMarker: true), .final(.shareStopped)),
        (.handshakeRefused(status: nil, porttyMarker: false), .retry),
        (.notPortty(status: 403), .final(.shareStopped)),
        (.unexpectedStatus(401), .final(.shareStopped)),
        (.notShared, .final(.shareStopped)),
        (.unreachable(.refused), .final(.shareStopped)),
        (.unreachable(.timeout), .retry),
        (.unreachable(.dns), .retry),
        (.unreachable(.offline), .retry),
        (.unreachable(.connectionLost), .retry),
        (.macFault, .retry),
        (.unexpectedStatus(500), .retry),
        (.malformedResponse("x"), .retry),
    ])
    func connectFailureVerdicts(error: MacBackendError, verdict: ReconnectPolicy.Verdict) {
        #expect(ReconnectPolicy.connectFailure(error) == verdict)
    }

    @Test func anErrorThatIsNotAMacErrorRetries() {
        #expect(ReconnectPolicy.connectFailure(CancellationError()) == .retry)
    }

    @Test(arguments: [
        (1000, "share stopped", ReconnectPolicy.Verdict.final(.shareStopped)),
        (1000, "session ended", .final(.sessionEnded)),
        (1000, "", .retry),
        (1008, "too slow", .retry),
        (1012, "service restart", .retry),
        (1006, "share stopped", .retry),
    ])
    func closeVerdictWrapsTheTerminalClassifier(code: Int, reason: String, verdict: ReconnectPolicy.Verdict) {
        #expect(ReconnectPolicy.closeVerdict(code: code, reason: reason) == verdict)
    }

    // MARK: PasteTracker

    @Test func aPasteIsDeliveredByThePongToItsPing() {
        var tracker = PasteTracker()
        #expect(tracker.pingSent() == 1)
        #expect(tracker.pingSent() == 2)
        tracker.awaitAck(pasteID: 7, pingIndex: 2)
        #expect(tracker.pong() == [])
        #expect(tracker.pong() == [7])
        #expect(tracker.pong() == [])
    }

    @Test func aSocketClosedBeforeThePongCutsThePasteShortAndResets() {
        var tracker = PasteTracker()
        _ = tracker.pingSent()
        tracker.awaitAck(pasteID: 3, pingIndex: 1)
        #expect(tracker.socketClosed() == [3])
        #expect(tracker.socketClosed() == [])
        // Counters restart for the next socket: its first ping is 1 again and a stale pong delivers nothing.
        #expect(tracker.pingSent() == 1)
        tracker.awaitAck(pasteID: 4, pingIndex: 1)
        #expect(tracker.pong() == [4])
    }

    @Test func aPongThatPassesSeveralPastesDeliversThemAll() {
        var tracker = PasteTracker()
        _ = tracker.pingSent()
        tracker.awaitAck(pasteID: 1, pingIndex: 1)
        _ = tracker.pingSent()
        tracker.awaitAck(pasteID: 2, pingIndex: 2)
        #expect(tracker.pong() == [1])
        #expect(tracker.pong() == [2])
    }

    // MARK: ManualClock

    @Test func aSleeperResumesOnlyAfterTimeReachesItsDeadline() async {
        let clock = ManualClock()
        let woke = Mutex(false)
        let task = Task {
            try? await clock.sleep(for: .seconds(3))
            woke.withLock { $0 = true }
        }
        await clock.settle()
        await clock.advance(by: .seconds(2))
        #expect(!woke.withLock { $0 })
        await clock.advance(by: .seconds(1))
        #expect(woke.withLock { $0 })
        await task.value
    }

    @Test func cancellingASleeperEndsItWithCancellationError() async {
        let clock = ManualClock()
        let task = Task { try await clock.sleep(for: .seconds(3)) }
        await clock.settle()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(clock.sleeperCount == 0)
    }

    @Test func aTaskCancelledBeforeItSleepsDoesNotPark() async {
        let clock = ManualClock()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await clock.sleep(for: .seconds(3))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(clock.sleeperCount == 0)
    }

    @Test func sleepersResumeInDeadlineOrder() async {
        let clock = ManualClock()
        let order = Mutex<[Int]>([])
        let later = Task {
            try? await clock.sleep(for: .seconds(5))
            order.withLock { $0.append(5) }
        }
        let sooner = Task {
            try? await clock.sleep(for: .seconds(2))
            order.withLock { $0.append(2) }
        }
        await clock.settle()
        await clock.advance(by: .seconds(10))
        await later.value
        await sooner.value
        #expect(order.withLock { $0 } == [2, 5])
        #expect(clock.uptime() == .seconds(10))
    }

    @Test func jumpMovesTimeInOneStep() async {
        let clock = ManualClock()
        let seen = Mutex<Duration?>(nil)
        let task = Task {
            try? await clock.sleep(for: .seconds(1))
            seen.withLock { $0 = clock.uptime() }
        }
        await clock.settle()
        await clock.jump(by: .seconds(60))
        await task.value
        #expect(seen.withLock { $0 } == .seconds(60))
    }
}
