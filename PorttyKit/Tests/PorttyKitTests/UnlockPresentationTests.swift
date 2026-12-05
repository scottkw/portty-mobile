import Foundation
import PorttyKit
import Testing

/// The Mac unlock panel's state-to-line rules (DesktopUnlockPanel.tsx, v2.0.1), ported. Time is passed in: each test
/// fixes one instant and moves `now` by hand.
@Suite("UnlockPresentationTests")
struct UnlockPresentationTests {
    let t0 = ContinuousClock.now

    private func line(
        _ status: UnlockStatus?, after: Duration = .zero, sentAgo: Duration? = nil, reconnecting: Bool = false
    ) -> UnlockLine {
        let now = t0 + after
        return UnlockPresentation.line(
            status: status, statusAt: status == nil ? nil : t0, sentAt: sentAgo.map { now - $0 }, reconnecting: reconnecting,
            now: now)
    }

    @Test func nothingYetIsTheHelpLine() {
        let l = line(nil)
        #expect(l.kind == .help)
        #expect(l.text == "Portty never saves it. Wrong tries count toward the Mac's own limit.")
        #expect(!l.blocksUnlock)
    }

    /// Demo Mode (05-03): its help line replaces the Phase 3 one; without the flag nothing changes.
    @Test func demoFlagGivesTheDemoHelpLine() {
        let demo = UnlockPresentation.line(status: nil, statusAt: nil, sentAt: nil, reconnecting: false, now: t0, demo: true)
        #expect(demo.kind == .help)
        #expect(demo.text == "Demo Mode accepts any password and doesn't send or save it.")
        #expect(UnlockPresentation.demoHelp == demo.text)
        #expect(!demo.blocksUnlock)
        #expect(line(nil).text == UnlockPresentation.help)
    }

    @Test func oneWrongTryIsTheWrongLineAsAnAlert() {
        let l = line(UnlockStatus(state: .failed, failures: 1))
        #expect(l.text == "Unlock didn't work. Check the password and try again.")
        #expect(l.detail == nil)
        #expect(l.isAlert)
        #expect(!l.blocksUnlock)
    }

    @Test func aSecondWrongTryAddsThePauseWarning() {
        let l = line(UnlockStatus(state: .failed, failures: 2))
        #expect(l.text == "Unlock didn't work. Check the password and try again.")
        #expect(l.detail == "If the next try fails, Unlock pauses for 15 minutes.")
    }

    @Test func theRateLimitCountsDownEachSecondThenUnlockComesBack() {
        let status = UnlockStatus(state: .rateLimited, failures: 0, waitMs: 12000)
        for s in 0..<12 {
            let l = line(status, after: .seconds(s))
            #expect(l.kind == .rateLimited)
            #expect(l.text == "Try again in \(12 - s) s")
            #expect(l.blocksUnlock)
        }
        let done = line(status, after: .seconds(12))
        #expect(done.kind == .help)
        #expect(!done.blocksUnlock)
    }

    /// After a wrong try the countdown sits under the wrong line; the announcement has no ticking number.
    @Test func aRateLimitAfterAWrongTryKeepsTheWrongLine() {
        let status = UnlockStatus(state: .rateLimited, failures: 1, waitMs: 3000)
        let first = line(status)
        let later = line(status, after: .milliseconds(1500))
        #expect(first.text == "Unlock didn't work. Check the password and try again.")
        #expect(first.detail == "Try again in 3 s")
        #expect(later.detail == "Try again in 2 s")
        #expect(first.announcement == later.announcement)
    }

    /// The Mac's own rounding (pauseWords): whole minutes rounded down, "in under 1 min" below one.
    @Test(arguments: [
        (900_000, "in 15 min"), (90_000, "in 1 min"), (60_000, "in 1 min"), (120_000, "in 2 min"), (30_000, "in under 1 min"),
    ])
    func thePauseSaysWhenInMinutes(waitMs: Int, words: String) {
        let l = line(UnlockStatus(state: .paused, failures: 3, waitMs: waitMs))
        #expect(l.kind == .paused)
        #expect(l.text == "Unlock is paused after 3 failed tries. Try again \(words), or unlock it at the Mac.")
        #expect(l.blocksUnlock)
        #expect(l.isAlert)
    }

    @Test func thePauseRunsOutIntoTheHelpLine() {
        let status = UnlockStatus(state: .paused, failures: 3, waitMs: 90_000)
        #expect(line(status, after: .seconds(31)).text.contains("in under 1 min"))
        #expect(line(status, after: .seconds(90)).kind == .help)
    }

    @Test func refusalsAndAccessibilityHaveTheirLines() {
        #expect(line(UnlockStatus(state: .refused, reason: .capsLock)).text
            == "Caps Lock is on at the Mac. Turn it off there, then try again.")
        #expect(line(UnlockStatus(state: .refused, reason: .unmappable)).text
            == "This password has a character Portty can't type. Unlock it at the Mac instead.")
        let access = line(UnlockStatus(state: .unavailable, reason: .accessibility))
        #expect(access.text == "Unlock needs Accessibility. On the Mac, allow Portty in Privacy & Security.")
        #expect(access.blocksUnlock)
        #expect(line(UnlockStatus(state: .refused, reason: .capsLock)).isAlert)
    }

    @Test func unlockingAndRetryingBlockUnlock() {
        let unlocking = line(UnlockStatus(state: .unlocking))
        #expect(unlocking.text == "Unlocking...")
        #expect(unlocking.blocksUnlock)
        let retrying = line(UnlockStatus(state: .retrying))
        #expect(retrying.text == "Trying once more...")
        #expect(retrying.blocksUnlock)
    }

    @Test func noAnswerWithinEightSecondsCouldNotRun() {
        let waiting = line(nil, sentAgo: .milliseconds(7999))
        #expect(waiting.kind == .unlocking)
        #expect(waiting.blocksUnlock)
        let gone = line(nil, sentAgo: .seconds(8))
        #expect(gone.text == "Couldn't unlock the Mac right now. Try again.")
        #expect(gone.isAlert)
        #expect(!gone.blocksUnlock)
        #expect(line(UnlockStatus(state: .error)).text == "Couldn't unlock the Mac right now. Try again.")
    }

    /// Trying again after a could-not-run answer waits for the new answer.
    @Test func aNewSendAfterAnErrorIsUnlockingAgain() {
        #expect(line(UnlockStatus(state: .error), after: .seconds(3), sentAgo: .seconds(1)).kind == .unlocking)
    }

    /// An answer clears the send (the model drops sentAt), so the timeout never fires over it.
    @Test func anAnswerBeforeTheTimeoutWins() {
        #expect(line(UnlockStatus(state: .failed, failures: 1), after: .seconds(20)).kind == .wrong)
    }

    @Test func reconnectingOutranksEverythingAndBlocksUnlock() {
        let l = line(UnlockStatus(state: .failed, failures: 2), reconnecting: true)
        #expect(l.text == "Reconnecting...")
        #expect(l.detail == nil)
        #expect(l.blocksUnlock)
    }
}
