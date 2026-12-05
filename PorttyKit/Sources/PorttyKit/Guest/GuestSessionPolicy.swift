import Foundation

/// What the model does for a guest policy decision. `announce` carries only the ending: every guest string is plan
/// 05-09's copy, under `#if GUEST_LINKS`.
public enum GuestAction: Sendable, Equatable {
    case suspendPage
    case resumePage
    case closeRelay
    case announce(GuestEnd)
    /// The open failed with no HTTP status: native asks /desktop/guest/check and feeds `checkResult` (D-14).
    case askCheck
}

/// One guest connection's rules, as a value: inputs in, actions out, so DesktopSessionModel only performs them.
/// No silent retry (CONTEXT D-16): only an admitted, active, not-ended guest may redial, because the Mac re-admits that
/// device at once with its stored grants and no prompt (guestshare.go Knock, RESEARCH Q4). Every other redial would
/// knock afresh and raise an Admit card at someone else's Mac.
public struct GuestSessionPolicy: Sendable {
    public private(set) var phase = GuestConnectionPhase.connecting
    public private(set) var ended: GuestEnd?
    /// The newest generation whose socket opened. A close from any other one is stale and changes nothing, so a late
    /// 4434 from a superseded socket cannot end a newer connection as replaced (RESEARCH Pitfall 4).
    public private(set) var generation: Int?
    public private(set) var active = true

    public init() {}

    /// The relay opened generation `n`'s socket.
    public mutating func opened(n: Int) {
        generation = n
    }

    public mutating func admission(_ state: GuestAdmission) {
        guard ended == nil else { return }
        phase = state == .waiting ? .waiting : .admitted
    }

    /// An opened socket closed. Closes of opens that failed never reach here as current: the page asks check for them.
    public mutating func relayClosed(n: Int, code: Int, reason: String, tailscaleUp: Bool) -> [GuestAction] {
        guard n == generation else { return [] }
        return end(GuestEndReason.forClose(DesktopClose(code: code, reason: reason), phase: phase, tailscaleUp: tailscaleUp))
    }

    /// The page's check after an open with no hello; `error` is the relay's last open failure (nil: the socket opened,
    /// and its close already went through `relayClosed`).
    public mutating func openFailed(_ error: MacBackendError?, tailscaleUp: Bool) -> [GuestAction] {
        guard ended == nil, let error else { return [] }
        if case .handshakeRefused(status: nil, _) = error { return [.askCheck] }
        let mapped = GuestEndReason.forOpenFailure(error, tailscaleUp: tailscaleUp)
        // An admitted guest's redial during a blip: the page's backoff keeps going, and beforeRedial lets it.
        if phase == .admitted, case .unreachable? = mapped { return [] }
        return end(mapped)
    }

    /// The native check's answer; nil when it threw or did not answer.
    public mutating func checkResult(_ result: GuestCheckResult?) -> [GuestAction] {
        end(result.flatMap(GuestEndReason.forCheck))
    }

    /// The page's own guest_final status (it also saw the close).
    public mutating func pageFinal(reason: String) -> [GuestAction] {
        end(GuestEnd(pageReason: reason))
    }

    /// The page asks before each redial; its own backoff (1, 2, 4, 8, 10 s) does the waiting. Anything but an admitted,
    /// active, live guest stops, and ends here if nothing ended it yet.
    public mutating func beforeRedial(tailscaleUp: Bool) -> (verdict: String, actions: [GuestAction]) {
        if ended == nil, active, phase == .admitted { return ("go", []) }
        return ("stop", end(phase == .waiting ? .lostWhileWaiting : .unreachable(tailscaleOff: !tailscaleUp)))
    }

    /// Background ends the connection; it is not redialled on return (D-16).
    public mutating func sceneBackgrounded() -> [GuestAction] {
        active = false
        guard ended == nil else { return [] }
        ended = .backgrounded
        return [.suspendPage, .closeRelay]
    }

    /// Back in the foreground: nothing resumes on its own.
    public mutating func sceneActive() -> [GuestAction] {
        active = true
        return []
    }

    /// The user's Reconnect: one new connection, and none while one is already starting.
    public mutating func reconnect() -> [GuestAction] {
        guard ended != nil else { return [] }
        ended = nil
        phase = .connecting
        generation = nil
        return [.resumePage]
    }

    private mutating func end(_ end: GuestEnd?) -> [GuestAction] {
        guard let end, ended == nil else { return [] }
        ended = end
        return [.suspendPage, .announce(end)]
    }
}
