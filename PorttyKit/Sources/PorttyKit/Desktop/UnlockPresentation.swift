import Foundation

/// The Mac's unlock progress (the protocol's `unlock` message, as the forked client reduces it). The viewer keeps no
/// counters of its own: failures, waits and the pause are the Mac's. Nothing typed is ever in it.
public struct UnlockStatus: Sendable, Equatable {
    public enum State: String, Sendable, Equatable {
        case idle
        case unlocking
        case retrying
        case unlocked
        case failed
        case rateLimited = "rate_limited"
        case paused
        case refused
        case unavailable
        case error
    }

    public enum Reason: String, Sendable, Equatable {
        case none = ""
        case capsLock = "caps_lock"
        case unmappable
        case accessibility
    }

    public let state: State
    public let failures: Int
    /// Rate limit or pause: how long until the Mac takes another try, in ms (0 when absent; at most an hour).
    public let waitMs: Int
    public let reason: Reason
    /// Unlocked only: Portty typed the password (false: the Mac was unlocked at its own keyboard).
    public let byPortty: Bool

    /// The client's bound on a wait (UNLOCK_MAX_WAIT_MS).
    public static let maxWaitMs = 3_600_000

    public init(state: State, failures: Int = 0, waitMs: Int = 0, reason: Reason = .none, byPortty: Bool = false) {
        self.state = state
        self.failures = max(0, failures)
        self.waitMs = min(max(0, waitMs), Self.maxWaitMs)
        self.reason = reason
        self.byPortty = byPortty
    }
}

/// What the Unlock This Mac sheet says under the field, one state at a time.
public struct UnlockLine: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case help, reconnecting, accessibility, unlocking, retrying, couldNotRun, wrong, rateLimited, paused, capsLock
        case unmappable
    }

    public let kind: Kind
    public let text: String
    /// A second line: the 15-minute pause warning, or the countdown under a wrong try.
    public var detail: String? = nil
    /// Unlock is disabled: unlocking, retrying, reconnecting, Accessibility, a countdown or the pause.
    public var blocksUnlock = false
    /// Failed, refused, could-not-run and paused lines (VoiceOver hears them as alerts).
    public var isAlert = false
    /// What VoiceOver hears once when the line changes. It holds no ticking number, so a countdown is not re-read
    /// (the Mac panel's countdown is aria-live off, with a hidden line said once).
    public var announcement: String
}

/// The Mac unlock panel's rules and copy, one to one (DesktopUnlockPanel.tsx at v2.0.1; the copy is the UI-SPEC's, with
/// "..." for the Mac's ellipsis character). Pure: time comes in as `now`, so a countdown is the caller's ticking.
public enum UnlockPresentation {
    /// NO_ANSWER_MS (line 23): no answer this long after a send counts as a send that failed.
    public static let noAnswer: Duration = .milliseconds(8000)

    // Lines 7-17.
    public static let help = "Portty never saves it. Wrong tries count toward the Mac's own limit."
    /// Demo Mode's help line in place of `help` (UI-SPEC U-09): the sample lock screen takes any password.
    public static let demoHelp = "Demo Mode accepts any password and doesn't send or save it."
    static let unlocking = "Unlocking..."
    static let retrying = "Trying once more..."
    static let wrong = "Unlock didn't work. Check the password and try again."
    static let warnPause = "If the next try fails, Unlock pauses for 15 minutes."
    static let capsLock = "Caps Lock is on at the Mac. Turn it off there, then try again."
    static let unmappable = "This password has a character Portty can't type. Unlock it at the Mac instead."
    static let accessibility = "Unlock needs Accessibility. On the Mac, allow Portty in Privacy & Security."
    static let couldNotRun = "Couldn't unlock the Mac right now. Try again."
    static let reconnecting = "Reconnecting..."
    static let rateLimitHint = "You can try again in a few seconds"
    static let pausedLead = "Unlock is paused after 3 failed tries."

    /// pauseWords (lines 36-40): whole minutes rounded down, "in under 1 min" below one.
    static func pauseWords(_ ms: Int) -> String {
        if ms < 60000 { return "in under 1 min" }
        let m = ms / 60000
        return m == 1 ? "in 1 min" : "in \(m) min"
    }

    /// The panel's line rules (lines 123-155), in its order. `statusAt` is when `status` arrived (waits count down from
    /// then); `sentAt` is the last send with no answer since (the panel's local pending and send_failed). `demo` swaps the
    /// help line for Demo Mode's.
    public static func line(
        status: UnlockStatus?, statusAt: ContinuousClock.Instant?, sentAt: ContinuousClock.Instant?, reconnecting: Bool,
        now: ContinuousClock.Instant, demo: Bool = false
    ) -> UnlockLine {
        let help = demo ? demoHelp : Self.help
        if reconnecting { return plain(.reconnecting, Self.reconnecting, blocks: true) }
        let waited = statusAt.map { now - $0 } ?? .zero
        let waitLeft = status.map { Duration.milliseconds($0.waitMs) - waited } ?? .zero
        // The panel's local pending: true while waiting for the first answer, false once that wait ran out.
        let pending = sentAt.map { now - $0 < noAnswer }
        let state = status?.state
        if state == .unavailable { return plain(.accessibility, accessibility, blocks: true) }
        if pending == true || state == .unlocking || state == .unlocked { return plain(.unlocking, unlocking, blocks: true) }
        if state == .retrying { return plain(.retrying, retrying, blocks: true) }
        if pending == false || state == .error { return plain(.couldNotRun, couldNotRun, alert: true) }
        guard let status else { return plain(.help, help) }
        switch status.state {
        case .failed:
            let detail = status.failures >= 2 ? warnPause : nil
            return UnlockLine(
                kind: .wrong, text: wrong, detail: detail, isAlert: true,
                announcement: detail.map { "\(wrong) \($0)" } ?? wrong)
        case .rateLimited where waitLeft > .zero:
            let seconds = max(1, Int((waitLeft / .seconds(1)).rounded(.up)))
            let countdown = "Try again in \(seconds) s"
            if status.failures >= 1 {
                return UnlockLine(
                    kind: .rateLimited, text: wrong, detail: countdown, blocksUnlock: true,
                    announcement: "\(wrong) \(rateLimitHint)")
            }
            return UnlockLine(kind: .rateLimited, text: countdown, blocksUnlock: true, announcement: rateLimitHint)
        case .paused where waitLeft > .zero:
            let ms = Int((waitLeft / .milliseconds(1)).rounded(.up))
            return UnlockLine(
                kind: .paused, text: "\(pausedLead) Try again \(pauseWords(ms)), or unlock it at the Mac.",
                blocksUnlock: true, isAlert: true, announcement: pausedLead)
        case .refused:
            return status.reason == .capsLock
                ? plain(.capsLock, capsLock, alert: true) : plain(.unmappable, unmappable, alert: true)
        case .idle, .rateLimited, .paused, .unavailable, .unlocking, .unlocked, .retrying, .error:
            // A spent wait, or nothing to say: the help line.
            return plain(.help, help)
        }
    }

    private static func plain(_ kind: UnlockLine.Kind, _ text: String, blocks: Bool = false, alert: Bool = false) -> UnlockLine {
        UnlockLine(kind: kind, text: text, blocksUnlock: blocks, isAlert: alert, announcement: text)
    }
}
