import Foundation

/// What one Mac shows on the host list. "Desktop off" is not a case: it is `desktopAlways == false` on a
/// ready record (UI-SPEC: a footer line under a Ready Mac), which makes the seven DISC-04 states.
public enum HostState: String, Sendable, Equatable, Codable, CaseIterable {
    case ready, nothingShared, notRunningPortty, otherAccount, tailscaleOff, unreachable
}

public enum HostStateMapper {
    /// One pure function from a probe outcome to exactly one state (02-RESEARCH Pattern 3). No `default`: a new
    /// `MacBackendError` or `UnreachableKind` case stops this compiling until it gets a row.
    ///
    /// The Mac behaviour it summarizes: `requireSameUser` answers 403 with `X-Portty: 1` for another account
    /// (whois.go sameUser); a Mac with nothing shared stops its share server so the port refuses
    /// (sessions.go, MetaRefused); `refuseLocalFault` answers 503 (macFault). A 200 with zero sessions is
    /// Nothing shared, never Ready with no rows (UI-SPEC zero-sessions rule), whatever the desktop flag says.
    ///
    /// A refused connection is always `.nothingShared` (CONTEXT Host states, user decision 2026-11-30), so the
    /// mapper takes no Portty-history input; see `isHedged` for how the history picks the copy.
    ///
    /// `tailscaleInterfaceUp` is whether the phone has a 100.64.0.0/10 address (RESEARCH A6): a DNS or offline
    /// failure means Tailscale off only when it does not.
    public static func map(_ outcome: Result<MacProbe, MacBackendError>, tailscaleInterfaceUp: Bool) -> HostState {
        switch outcome {
        case .success(let probe):
            return probe.sessions.isEmpty ? .nothingShared : .ready
        case .failure(let error):
            switch error {
            case .otherAccount:
                return .otherAccount
            case .macFault:
                return .unreachable
            case .notPortty, .notShared, .desktopOff, .unsupportedMediaType, .unexpectedStatus,
                 .malformedResponse, .handshakeRefused, .unsupported:
                return .notRunningPortty
            case .unreachable(let kind):
                switch kind {
                case .refused:
                    return .nothingShared
                case .tls:
                    return .notRunningPortty
                case .dns, .offline:
                    return tailscaleInterfaceUp ? .unreachable : .tailscaleOff
                case .timeout, .connectionLost, .cancelled, .other:
                    return .unreachable
                }
            }
        }
    }

    /// True only for Nothing shared on a Mac that has never answered as Portty (a 200 probe, or a 403 with the
    /// Portty marker): the host list then shows "Nothing shared, or Portty isn't running". A refusal alone
    /// never yields `.notRunningPortty`; the Mac's own client cannot tell the two apart either (CONTEXT Host
    /// states, user decision 2026-11-30, answering RESEARCH A15).
    public static func isHedged(_ state: HostState, seenPortty: Bool) -> Bool {
        state == .nothingShared && !seenPortty
    }
}
