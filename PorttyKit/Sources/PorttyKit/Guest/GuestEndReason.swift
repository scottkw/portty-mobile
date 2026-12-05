import Foundation

/// How a guest connection ended for good (CONTEXT D-15, D-16). Every case is final: nothing redials until the user
/// asks (plan 05-09's Reconnect, Ask Again, Try Again).
public enum GuestEnd: Sendable, Equatable {
    case denied
    case admitTimeout
    case revoked
    case shareEnded
    case linkInvalid
    case deviceNotAllowed
    case replaced
    case tooManyViewers
    /// The socket dropped while the Mac's owner had not answered Admit; a redial would raise a new Admit card.
    case lostWhileWaiting
    /// The app went to the background; the connection is not redialled on return (D-16).
    case backgrounded
    /// The first connect never got an answer. `tailscaleOff`: this device has no tailnet address.
    case unreachable(tailscaleOff: Bool)
}

/// Where the guest stands at the share server's Admit prompt (guest_viewer.go:124-170).
public enum GuestConnectionPhase: Sendable, Equatable {
    case connecting
    case waiting
    case admitted
}

/// Pure mappers from what the share server or the network said to one `GuestEnd`, or nil when the page may go on.
/// No `default`: a new `DesktopClose`, `MacBackendError` or `GuestCheckResult` case stops this compiling until it gets
/// a row here and in GuestEndReasonTests.
public enum GuestEndReason {
    /// A close of an opened guest socket. Codes are guest_viewer.go:11-31 and desktopClient.ts GUEST_CLOSE; 4410 is
    /// share ended on the guest route (GUEST_CLOSE), and 4429 is final here though upstream retries it (D-16, plan 03-08).
    /// Any other close: an admitted guest may redial (the Mac re-admits it silently, guestshare.go Knock); one still
    /// waiting would knock afresh, so it ends; one that never got that far could not reach the Mac.
    public static func forClose(_ close: DesktopClose, phase: GuestConnectionPhase, tailscaleUp: Bool) -> GuestEnd? {
        switch close {
        case .tokenRejected: .linkInvalid
        case .desktopOff, .shareEnded: .shareEnded
        case .full: .tooManyViewers
        case .denied: .denied
        case .admitTimeout: .admitTimeout
        case .revoked: .revoked
        case .replaced: .replaced
        // v2.0.x Macs never send it to v2.0.x clients.
        case .protocolVersion: .unreachable(tailscaleOff: false)
        case .other:
            switch phase {
            case .admitted: nil
            case .waiting: .lostWhileWaiting
            case .connecting: .unreachable(tailscaleOff: !tailscaleUp)
            }
        }
    }

    /// A guest open that failed before the upgrade (desktop_guest_routes.go: 401 or 410 link gone, 403 not a personal
    /// tailnet device, 429 full). A refusal with no status returns nil: native then asks /desktop/guest/check (D-14).
    public static func forOpenFailure(_ error: MacBackendError, tailscaleUp: Bool) -> GuestEnd? {
        switch error {
        case .handshakeRefused(status: 401?, _), .handshakeRefused(status: 410?, _): .linkInvalid
        case .handshakeRefused(status: 403?, _): .deviceNotAllowed
        case .handshakeRefused(status: 429?, _): .tooManyViewers
        case .handshakeRefused(status: nil, _): nil
        case .unreachable: .unreachable(tailscaleOff: !tailscaleUp)
        case .handshakeRefused, .otherAccount, .notPortty, .macFault, .notShared, .desktopOff, .unsupportedMediaType,
             .unexpectedStatus, .malformedResponse, .unsupported:
            .unreachable(tailscaleOff: false)
        }
    }

    /// The native /desktop/guest/check answer (LiveMacBackend.guestCheckResult). ok and other say nothing new.
    public static func forCheck(_ result: GuestCheckResult) -> GuestEnd? {
        switch result {
        case .ok, .other: nil
        case .linkInvalid: .linkInvalid
        case .refused: .deviceNotAllowed
        case .full: .tooManyViewers
        }
    }
}

public extension GuestEnd {
    /// The page's guest_final reasons (desktopClient.ts GuestCloseReason); an unknown one is nil.
    init?(pageReason: String) {
        guard let end = Self.pageReasons[pageReason] else { return nil }
        self = end
    }

    private static let pageReasons: [String: GuestEnd] = [
        "denied": .denied, "admit_timeout": .admitTimeout, "revoked": .revoked, "share_ended": .shareEnded,
        "token_invalid": .linkInvalid, "replaced": .replaced,
    ]
}
