import Foundation

/// Why a session ended for good: no automatic retry follows any of these.
public enum FinalState: Sendable, Equatable {
    case shareStopped
    case sessionEnded
    case otherAccount
}

/// Reconnect timing and verdicts, ported from the Mac web client: frontend/src/lib/relayClient.ts lines 168-194
/// (RECONNECT, backoffDelayMs) and closeReasons.ts lines 40-55 (shareInfoVerdict).
public enum ReconnectPolicy {
    public static let minimum: Duration = .seconds(1)
    public static let maximum: Duration = .seconds(30)
    public static let jitter = 0.2
    /// Backoff restarts only after a connection stayed open this long.
    public static let healthyReset: Duration = .seconds(30)
    public static let ping: Duration = .seconds(15)
    /// Silence after the first pong that earns a probe ping.
    public static let dead: Duration = .seconds(40)
    public static let probeGrace: Duration = .seconds(5)
    public static let bannerDelay: Duration = .seconds(3)
    /// A watchdog tick later than this counts as a wake from sleep.
    public static let wakeGap: Duration = .seconds(5)
    public static let wakeMinGap: Duration = .seconds(5)
    /// No host frame this long after a dial drops the attempt.
    public static let connect: Duration = .seconds(15)
    /// Watchdog period (relayClient.ts ticks once a second).
    public static let tick: Duration = .seconds(1)
    /// UI-SPEC "Reconnecting banner after 20 seconds" (a UI-SPEC default, not a Mac constant).
    public static let stillTrying: Duration = .seconds(20)

    public enum Verdict: Sendable, Equatable {
        case final(FinalState)
        case retry
    }

    /// relayClient.ts backoffDelayMs: `random` is in [0, 1). The exponent is capped so the shift cannot overflow.
    public static func backoff(attempt: Int, random: Double) -> Duration {
        let exponent = min(max(attempt, 0), 20)
        let base = min(30_000, 1_000 << exponent)
        let delay = (Double(base) * (1 - jitter + 2 * jitter * random)).rounded()
        return .milliseconds(min(30_000, Int(delay)))
    }

    /// Port of shareInfoVerdict for a failed mint, info, plugin-config or dial. 403 with the X-Portty marker is the
    /// other account; 401 or 403 without it means the share was turned off; a 404 cannot tell share-off from
    /// session-gone mid-gap, so it reads as share stopped; a refused redial means the Mac stopped its share
    /// server. Everything else may heal and retries.
    public static func connectFailure(_ error: Error) -> Verdict {
        guard let error = error as? MacBackendError else { return .retry }
        switch error {
        case .otherAccount:
            return .final(.otherAccount)
        case .handshakeRefused(let status, let marker):
            if status == 403 && marker { return .final(.otherAccount) }
            if status == 401 || status == 403 || status == 404 { return .final(.shareStopped) }
            return .retry
        case .notPortty(let status):
            return status == 401 || status == 403 ? .final(.shareStopped) : .retry
        case .unexpectedStatus(let status):
            return status == 401 || status == 403 ? .final(.shareStopped) : .retry
        case .notShared, .unreachable(.refused):
            return .final(.shareStopped)
        default:
            return .retry
        }
    }

    public static func closeVerdict(code: Int, reason: String) -> Verdict {
        switch TerminalCloseVerdict.classify(code: code, reason: reason) {
        case .final(.shareStopped): .final(.shareStopped)
        case .final(.sessionEnded): .final(.sessionEnded)
        case .retry: .retry
        }
    }
}
