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
