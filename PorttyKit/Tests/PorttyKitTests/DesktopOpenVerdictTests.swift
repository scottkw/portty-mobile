import Testing
@testable import PorttyKit

@Suite("DesktopOpenVerdictTests")
struct DesktopOpenVerdictTests {
    private static func refused(_ status: Int?, marker: Bool = false) -> MacBackendError {
        .handshakeRefused(status: status, porttyMarker: marker)
    }

    @Test(arguments: [
        // The relay re-minted once already: a 401 that reaches check is the second refusal.
        (refused(401), DesktopCheckVerdict.token, DesktopFinalState?.some(.refused)),
        (refused(410), .off, .desktopOff),
        (refused(404), .off, .desktopOff),
        (MacBackendError.desktopOff, .off, .desktopOff),
        (refused(403, marker: true), .otherAccount, .otherAccount),
        (MacBackendError.otherAccount, .otherAccount, .otherAccount),
        // The page has no "full" verdict: it hears retry and native stops it (CONTEXT D-07).
        (refused(429), .retry, .tooManyViewers),
        (refused(403), .retry, nil),
        (refused(nil), .retry, nil),
        (refused(500), .retry, nil),
        (MacBackendError.unreachable(.timeout), .retry, nil),
        (MacBackendError.unsupportedMediaType, .retry, nil),
        (MacBackendError.notShared, .retry, nil),
        (MacBackendError.macFault, .retry, nil),
        (MacBackendError.notPortty(status: 403), .retry, nil),
        (MacBackendError.unexpectedStatus(410), .retry, nil),
        (MacBackendError.malformedResponse("x"), .retry, nil),
        (MacBackendError.unsupported("x"), .retry, nil),
    ])
    func openFailure(error: MacBackendError, check: DesktopCheckVerdict, final: DesktopFinalState?) {
        #expect(DesktopOpenVerdict.check(for: error) == check)
        #expect(DesktopOpenVerdict.final(for: error) == final)
    }

    @Test(arguments: [
        (4410, DesktopFinalState?.some(.desktopOff)),
        (4429, .tooManyViewers),
        // Each open mints a fresh capability and a handshake 401 already got its one re-mint.
        (4401, .refused),
        (1012, nil),
        (1006, nil),
        (1000, nil),
        (4430, nil),
    ])
    func close(code: Int, final: DesktopFinalState?) {
        #expect(DesktopOpenVerdict.final(forClose: DesktopClose(code: code, reason: "")) == final)
    }

    @Test func wireStringsMatchThePageCheckVerdict() {
        #expect(DesktopCheckVerdict.token.rawValue == "token")
        #expect(DesktopCheckVerdict.off.rawValue == "off")
        #expect(DesktopCheckVerdict.otherAccount.rawValue == "other_account")
        #expect(DesktopCheckVerdict.retry.rawValue == "retry")
    }
}
