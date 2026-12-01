import Foundation
import Testing
@testable import PorttyKit

@Suite("UnreachableKindTests")
struct UnreachableKindTests {
    @Test(arguments: [
        (-1004, nil, nil, UnreachableKind.refused),
        (-1200, 3, -9816, .refused),
        (-1005, 1, 54, .connectionLost),
        (-1005, 1, 61, .connectionLost),
        (-1005, nil, nil, .connectionLost),
        (-1005, 1, 32, .connectionLost),
        (-1200, 3, -9806, .tls),
        (-1200, nil, nil, .tls),
        (-1202, nil, nil, .tls),
        (-1201, nil, nil, .tls),
        (-1206, nil, nil, .tls),
        (-1001, nil, nil, .timeout),
        (-1003, nil, nil, .dns),
        (-1006, nil, nil, .dns),
        (-1009, nil, nil, .offline),
        (-999, nil, nil, .cancelled),
        (-1011, nil, nil, .other(-1011)),
    ] as [(Int, Int?, Int?, UnreachableKind)])
    func classifyTable(code: Int, domain: Int?, streamCode: Int?, expected: UnreachableKind) {
        let shape = NetworkErrorShape(urlErrorCode: code, streamErrorDomain: domain, streamErrorCode: streamCode)
        #expect(UnreachableKind.classify(shape) == expected)
    }

    /// Failure shapes measured on the iPhone and iPad in plan 02-06 (Fixtures/probe/unreachable-shapes.json, generated
    /// from the device results, never edited by hand).
    struct DeviceShape: Decodable, Sendable, CustomTestStringConvertible {
        let device: String
        let scenario: String
        let status: Int?
        let shape: NetworkErrorShape?
        let tailscaleInterfaceUp: Bool
        let expectedState: HostState

        var testDescription: String { "\(device) \(scenario)" }

        static func all() throws -> [DeviceShape] {
            let url = try #require(Bundle.module.url(forResource: "unreachable-shapes", withExtension: "json", subdirectory: "Fixtures/probe"))
            return try JSONDecoder().decode([DeviceShape].self, from: Data(contentsOf: url))
        }

        /// A status entry is the probe's HTTP answer; the nothingShared scenario's 200 is the Mac with zero sessions.
        var outcome: Result<MacProbe, MacBackendError> {
            if let shape { return .failure(.unreachable(UnreachableKind.classify(shape))) }
            let status = status ?? 0
            if status == 200 { return .success(MacProbe(sessions: [], desktopAlways: true)) }
            return .failure(MacBackendError.classify(status: status, headers: [:], context: .probe))
        }

        /// The iPhone read its tailnet address as present with the VPN off (02-SPIKE-RESULTS A6, note 3), so that
        /// one record's interface flag is wrong, not the mapper.
        var interfaceReadingKnownWrong: Bool { scenario == "tailscaleOff" && tailscaleInterfaceUp }
    }

    @Test func deviceShapeFixtureHasEveryRecord() throws {
        let shapes = try DeviceShape.all()
        #expect(shapes.count == 10)
        #expect(Set(shapes.map(\.device)) == ["iphone", "ipad"])
    }

    @Test(arguments: try DeviceShape.all())
    func deviceShapesMapToExpectedStates(_ entry: DeviceShape) {
        if entry.interfaceReadingKnownWrong {
            // A6 limitation: with a stale "up" reading the mapper says Can't reach, never a false Tailscale off.
            #expect(HostStateMapper.map(entry.outcome, tailscaleInterfaceUp: true) == .unreachable)
            // A correct (down) reading gives the expected state, so re-reading the interface after a DNS failure fixes it.
            #expect(HostStateMapper.map(entry.outcome, tailscaleInterfaceUp: false) == entry.expectedState)
        } else {
            #expect(HostStateMapper.map(entry.outcome, tailscaleInterfaceUp: entry.tailscaleInterfaceUp) == entry.expectedState)
        }
        // A refusal from a device never seen as Portty shows the hedged copy, never Not running Portty (CONTEXT Host states).
        if entry.expectedState == .nothingShared {
            #expect(HostStateMapper.isHedged(entry.expectedState, seenPortty: entry.scenario == "nothingShared") == (entry.scenario == "notPorttyDevice"))
        }
        #expect(!(entry.scenario == "notPorttyDevice" && entry.expectedState == .notRunningPortty))
    }
}
