import Foundation

/// The page's `CheckVerdict` (forked desktopClient.ts). Native answers `check` only after a failed open, so 'ok' is
/// never needed; the page has no 'full' verdict, so too many viewers answers retry and native stops it instead.
public enum DesktopCheckVerdict: String, Sendable {
    case token
    case off
    case otherAccount = "other_account"
    case retry
}

/// The outcomes that end a desktop connection for good: no automatic retry (CONTEXT D-06, D-07, D-11).
public enum DesktopFinalState: Sendable, Equatable {
    case desktopOff
    case tooManyViewers
    case otherAccount
    /// Refused after the relay's one re-mint (401 or 4401).
    case refused
}

/// Answers the page's `check` from the last /desktop/ws open failure, replacing the Mac's /desktop/check
/// (D-05 reconciled), and picks final states from open failures and close codes. Handshake statuses are
/// desktop_routes.go: 401 token, 410 off, 429 full; 403 with X-Portty is the same-user gate.
public enum DesktopOpenVerdict {
    public static func check(for error: MacBackendError) -> DesktopCheckVerdict {
        switch final(for: error) {
        case .refused: .token
        case .desktopOff: .off
        case .otherAccount: .otherAccount
        case .tooManyViewers, nil: .retry
        }
    }

    /// Exhaustive with no catch-all, so a new MacBackendError case must be placed here on purpose.
    public static func final(for error: MacBackendError) -> DesktopFinalState? {
        switch error {
        // The relay re-mints once on a 401 before it reports one (DesktopSignalRelay.connect).
        case .handshakeRefused(status: 401?, _): .refused
        case .handshakeRefused(status: 403?, porttyMarker: true), .otherAccount: .otherAccount
        case .handshakeRefused(status: 404?, _), .handshakeRefused(status: 410?, _), .desktopOff: .desktopOff
        case .handshakeRefused(status: 429?, _): .tooManyViewers
        case .handshakeRefused: nil
        case .notPortty, .macFault, .notShared, .unsupportedMediaType, .unexpectedStatus, .malformedResponse,
             .unreachable, .unsupported: nil
        }
    }

    public static func final(forClose close: DesktopClose) -> DesktopFinalState? {
        switch close {
        case .desktopOff: .desktopOff
        // Final per CONTEXT D-07, although the upstream viewer retries (RESEARCH Finding 6).
        case .full: .tooManyViewers
        // Every open mints a fresh capability, so a 4401 is a refusal of a new one, never a stale one.
        case .tokenRejected: .refused
        case .protocolVersion, .denied, .admitTimeout, .revoked, .shareEnded, .replaced, .other: nil
        }
    }
}
