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
    /// Failed, refused and could-not-run lines (VoiceOver hears them as alerts).
    public var isAlert = false
    /// What VoiceOver hears once when the line changes; it holds no ticking number, so a countdown is not re-read.
    public var announcement: String { text }
}

/// The Mac unlock panel's rules (DesktopUnlockPanel.tsx at v2.0.1). Pure: time comes in as `now`.
public enum UnlockPresentation {
    /// NO_ANSWER_MS (DesktopUnlockPanel.tsx line 23).
    public static let noAnswer: Duration = .milliseconds(8000)

    public static func line(
        status: UnlockStatus?, statusAt: ContinuousClock.Instant?, sentAt: ContinuousClock.Instant?, reconnecting: Bool,
        now: ContinuousClock.Instant
    ) -> UnlockLine {
        UnlockLine(kind: .help, text: "")
    }
}
