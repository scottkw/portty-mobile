import Testing
@testable import PorttyKit

/// Every guest ending maps to one final state (GUEST-03, CONTEXT D-15, RESEARCH Q4). The mappers have no `default`:
/// a new DesktopClose, MacBackendError or GuestCheckResult case stops them compiling, and its row goes here.
@Suite("GuestEndReasonTests")
struct GuestEndReasonTests {
    struct CloseRow: Sendable, CustomTestStringConvertible {
        let close: DesktopClose
        let connecting: GuestEnd?
        let waiting: GuestEnd?
        let admitted: GuestEnd?
        var testDescription: String { "\(close)" }
    }

    static let off = GuestEnd.unreachable(tailscaleOff: true)

    static let closes: [CloseRow] = [
        CloseRow(close: .tokenRejected, connecting: .linkInvalid, waiting: .linkInvalid, admitted: .linkInvalid),
        CloseRow(close: .desktopOff, connecting: .shareEnded, waiting: .shareEnded, admitted: .shareEnded),
        CloseRow(close: .shareEnded, connecting: .shareEnded, waiting: .shareEnded, admitted: .shareEnded),
        CloseRow(close: .full, connecting: .tooManyViewers, waiting: .tooManyViewers, admitted: .tooManyViewers),
        CloseRow(close: .denied, connecting: .denied, waiting: .denied, admitted: .denied),
        CloseRow(close: .admitTimeout, connecting: .admitTimeout, waiting: .admitTimeout, admitted: .admitTimeout),
        CloseRow(close: .revoked, connecting: .revoked, waiting: .revoked, admitted: .revoked),
        CloseRow(close: .replaced, connecting: .replaced, waiting: .replaced, admitted: .replaced),
        CloseRow(
            close: .protocolVersion, connecting: .unreachable(tailscaleOff: false), waiting: .unreachable(tailscaleOff: false),
            admitted: .unreachable(tailscaleOff: false)),
        // Tailscale is down in these rows, so a first connect that got no answer says so.
        CloseRow(close: .other(code: 1006, reason: ""), connecting: off, waiting: .lostWhileWaiting, admitted: nil),
        CloseRow(close: .other(code: 1000, reason: ""), connecting: off, waiting: .lostWhileWaiting, admitted: nil),
    ]

    @Test(arguments: closes)
    func closeMapsByPhase(row: CloseRow) {
        #expect(GuestEndReason.forClose(row.close, phase: .connecting, tailscaleUp: false) == row.connecting)
        #expect(GuestEndReason.forClose(row.close, phase: .waiting, tailscaleUp: false) == row.waiting)
        #expect(GuestEndReason.forClose(row.close, phase: .admitted, tailscaleUp: false) == row.admitted)
    }

    @Test(arguments: [4401, 4410, 4429, 4430, 4431, 4432, 4433, 4434])
    func everyGuestCodeIsFinalEvenWhenAdmitted(code: Int) {
        #expect(GuestEndReason.forClose(DesktopClose(code: code, reason: ""), phase: .admitted, tailscaleUp: true) != nil)
    }

    @Test func tailscaleUpIsNotOff() {
        #expect(GuestEndReason.forClose(.other(code: 1006, reason: ""), phase: .connecting, tailscaleUp: true)
            == .unreachable(tailscaleOff: false))
    }

    static let failures: [(MacBackendError, GuestEnd?)] = [
        (.handshakeRefused(status: 401, porttyMarker: true), .linkInvalid),
        (.handshakeRefused(status: 410, porttyMarker: false), .linkInvalid),
        (.handshakeRefused(status: 403, porttyMarker: true), .deviceNotAllowed),
        (.handshakeRefused(status: 403, porttyMarker: false), .deviceNotAllowed),
        (.handshakeRefused(status: 429, porttyMarker: true), .tooManyViewers),
        (.handshakeRefused(status: nil, porttyMarker: false), nil),
        (.handshakeRefused(status: 500, porttyMarker: true), .unreachable(tailscaleOff: false)),
        (.unreachable(.dns), off),
        (.unreachable(.timeout), off),
        (.otherAccount, .unreachable(tailscaleOff: false)),
        (.notPortty(status: 404), .unreachable(tailscaleOff: false)),
        (.macFault, .unreachable(tailscaleOff: false)),
        (.notShared, .unreachable(tailscaleOff: false)),
        (.desktopOff, .unreachable(tailscaleOff: false)),
        (.unsupportedMediaType, .unreachable(tailscaleOff: false)),
        (.unexpectedStatus(502), .unreachable(tailscaleOff: false)),
        (.malformedResponse("x"), .unreachable(tailscaleOff: false)),
        (.unsupported("x"), .unreachable(tailscaleOff: false)),
    ]

    @Test(arguments: failures)
    func openFailureMaps(error: MacBackendError, expected: GuestEnd?) {
        #expect(GuestEndReason.forOpenFailure(error, tailscaleUp: false) == expected)
    }

    @Test(arguments: [
        (GuestCheckResult.ok, GuestEnd?.none),
        (.linkInvalid(status: 401), .linkInvalid),
        (.linkInvalid(status: 410), .linkInvalid),
        (.refused, .deviceNotAllowed),
        (.full, .tooManyViewers),
        (.other(status: 500), nil),
    ])
    func checkMaps(result: GuestCheckResult, expected: GuestEnd?) {
        #expect(GuestEndReason.forCheck(result) == expected)
    }

    @Test(arguments: [
        ("denied", GuestEnd?.some(.denied)),
        ("admit_timeout", .admitTimeout),
        ("revoked", .revoked),
        ("share_ended", .shareEnded),
        ("token_invalid", .linkInvalid),
        ("replaced", .replaced),
        ("full", nil),
        ("", nil),
    ])
    func pageReasonMaps(reason: String, expected: GuestEnd?) {
        #expect(GuestEnd(pageReason: reason) == expected)
    }
}
