import Foundation
import PorttyKit
import Synchronization
import Testing
@testable import Portty

private final class Seen: Sendable {
    private let store = Mutex<[ViewerOutbound]>([])
    func append(_ event: ViewerOutbound) { store.withLock { $0.append(event) } }
    func contains(_ match: (ViewerOutbound) -> Bool) -> Bool { store.withLock { $0.contains(where: match) } }
}

/// The native signalling relay against a real Mac's /desktop/ws (DESK-01). Stops at the handshake: it sends only
/// the viewer's protocol hello (the Mac speaks only after it, manager.go ServeDesktopViewerAs), never an offer or
/// input, and changes no Mac setting.
@Suite("DesktopRelayLiveTests")
struct DesktopRelayLiveTests {
    private static let viewerHello = #"{"type":"hello","v":1,"caps":{"video":1}}"#

    private static func type(of frame: String) -> String? {
        let object = try? JSONSerialization.jsonObject(with: Data(frame.utf8)) as? [String: Any]
        return object?["type"] as? String
    }

    /// Runs only against a real Mac with the desktop available: set PORTTY_TEST_HOST to its MagicDNS name.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PORTTY_TEST_HOST"] != nil))
    func liveRelayReachesMac() async throws {
        let name = try #require(ProcessInfo.processInfo.environment["PORTTY_TEST_HOST"])
        let relay = DesktopSignalRelay(backend: LiveMacBackend(host: try MacHost(name)))
        let seen = Seen()
        let collector = Task { for await event in relay.events { seen.append(event) } }
        defer { collector.cancel() }

        await relay.open(n: 1)
        let failure = await relay.lastOpenFailure
        #expect(failure == nil, "open failed: \(String(describing: failure))")
        #expect(await wait(.seconds(5)) { seen.contains { $0 == .signalOpened(n: 1) } })

        await relay.send(n: 1, frame: Self.viewerHello)
        let gotHello = await wait(.seconds(10)) {
            seen.contains { if case .signalFrame(1, let text) = $0 { Self.type(of: text) == "hello" } else { false } }
        }
        await relay.close(n: 1, code: 1000)
        print("RELAY hello=\(gotHello ? "yes" : "no")")
        #expect(gotHello)
    }

    private func wait(_ timeout: Duration, until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
