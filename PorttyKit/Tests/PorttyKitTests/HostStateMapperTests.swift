import Foundation
import Testing
@testable import PorttyKit

@Suite("HostStateMapperTests")
struct HostStateMapperTests {
    private static let session = SessionMeta(id: "s1", name: "work", status: "running", url: "https://m.invalid:7444/sessions/s1")

    private func probe(sessions: Int, desktop: Bool = true) -> Result<MacProbe, MacBackendError> {
        .success(MacProbe(sessions: Array(repeating: Self.session, count: sessions), desktopAlways: desktop))
    }

    @Test func oneOrMoreSessionsIsReady() {
        #expect(HostStateMapper.map(probe(sessions: 1), tailscaleInterfaceUp: true) == .ready)
        #expect(HostStateMapper.map(probe(sessions: 3, desktop: false), tailscaleInterfaceUp: true) == .ready)
    }

    @Test(arguments: [true, false])
    func zeroSessionsIsNothingSharedWhateverDesktopSays(desktop: Bool) {
        #expect(HostStateMapper.map(probe(sessions: 0, desktop: desktop), tailscaleInterfaceUp: true) == .nothingShared)
    }

    /// Every MacBackendError case, with the state it must map to. A new case added to the enum makes the
    /// mapper's exhaustive switch stop compiling; this table is where its row goes.
    private static let errorRows: [(MacBackendError, HostState)] = [
        (.otherAccount, .otherAccount),
        (.notPortty(status: 403), .notRunningPortty),
        (.notPortty(status: 404), .notRunningPortty),
        (.macFault, .unreachable),
        (.notShared, .notRunningPortty),
        (.desktopOff, .notRunningPortty),
        (.unsupportedMediaType, .notRunningPortty),
        (.unexpectedStatus(500), .notRunningPortty),
        (.malformedResponse("x"), .notRunningPortty),
        (.handshakeRefused(status: 403, porttyMarker: true), .notRunningPortty),
        (.handshakeRefused(status: nil, porttyMarker: false), .notRunningPortty),
        (.unsupported("x"), .notRunningPortty),
    ]

    @Test(arguments: errorRows)
    func errorMapsToItsState(row: (MacBackendError, HostState)) {
        for up in [true, false] {
            #expect(HostStateMapper.map(.failure(row.0), tailscaleInterfaceUp: up) == row.1)
        }
    }

    /// Every UnreachableKind case: (kind, state when the tailnet interface is up, state when it is down).
    private static let kindRows: [(UnreachableKind, HostState, HostState)] = [
        (.refused, .nothingShared, .nothingShared),
        (.timeout, .unreachable, .unreachable),
        (.dns, .unreachable, .tailscaleOff),
        (.tls, .notRunningPortty, .notRunningPortty),
        (.offline, .unreachable, .tailscaleOff),
        (.connectionLost, .unreachable, .unreachable),
        (.cancelled, .unreachable, .unreachable),
        (.other(-1234), .unreachable, .unreachable),
    ]

    @Test(arguments: kindRows)
    func unreachableKindMapsToItsState(row: (UnreachableKind, HostState, HostState)) {
        #expect(HostStateMapper.map(.failure(.unreachable(row.0)), tailscaleInterfaceUp: true) == row.1)
        #expect(HostStateMapper.map(.failure(.unreachable(row.0)), tailscaleInterfaceUp: false) == row.2)
    }

    @Test func refusalNeverMeansNotRunningPortty() {
        for up in [true, false] {
            #expect(HostStateMapper.map(.failure(.unreachable(.refused)), tailscaleInterfaceUp: up) != .notRunningPortty)
        }
    }

    @Test func hedgeOnlyForNothingSharedNeverSeenAsPortty() {
        for state in HostState.allCases {
            #expect(HostStateMapper.isHedged(state, seenPortty: true) == false)
            #expect(HostStateMapper.isHedged(state, seenPortty: false) == (state == .nothingShared))
        }
    }

    /// Order independence: the same outcome gives the same state however the Macs are probed or refreshed.
    @Test func mappingIsDeterministicUnderShuffling() {
        var inputs: [(Result<MacProbe, MacBackendError>, Bool)] = Self.errorRows.map { (.failure($0.0), true) }
        inputs += Self.kindRows.flatMap { [(Result<MacProbe, MacBackendError>.failure(.unreachable($0.0)), true), (.failure(.unreachable($0.0)), false)] }
        inputs += [(probe(sessions: 0), true), (probe(sessions: 2), false)]
        let first = inputs.map { HostStateMapper.map($0.0, tailscaleInterfaceUp: $0.1) }
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<20 {
            let order = Array(inputs.indices).shuffled(using: &rng)
            for index in order {
                #expect(HostStateMapper.map(inputs[index].0, tailscaleInterfaceUp: inputs[index].1) == first[index])
            }
        }
    }
}
