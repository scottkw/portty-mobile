import Foundation

/// Mirrors IsTerminalClose, internal/relay/close_reasons.go lines 27-31: a close is final only for
/// code 1000 with "share stopped" or "session ended". Everything else (1000 alone, 1012 "service restart",
/// 1008 "too slow", abnormal closes) is retryable. The strings are wire values.
public enum TerminalCloseVerdict: Equatable, Sendable {
    case final(FinalReason)
    case retry

    public enum FinalReason: Equatable, Sendable {
        case shareStopped
        case sessionEnded
    }

    public static func classify(code: Int, reason: String) -> TerminalCloseVerdict {
        guard code == 1000 else { return .retry }
        switch reason {
        case "share stopped": return .final(.shareStopped)
        case "session ended": return .final(.sessionEnded)
        default: return .retry
        }
    }
}
