import Foundation
import PorttyKit
import Testing
@testable import Portty

/// The live guest socket and check against a real Share Desktop link (GUEST-02). Runs only when PORTTY_TEST_GUEST_LINK
/// holds a link the Mac's owner created; without it the suite is skipped. It sends only the viewer's protocol hello,
/// never an offer or input, and prints nothing that contains the link or its token.
@Suite("GuestLiveTests", .enabled(if: ProcessInfo.processInfo.environment["PORTTY_TEST_GUEST_LINK"] != nil))
struct GuestLiveTests {
    private static let viewerHello = #"{"type":"hello","v":1,"caps":{"video":1}}"#

    private static func object(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
    }

    @Test func liveGuestSocketAndCheck() async throws {
        let text = try #require(ProcessInfo.processInfo.environment["PORTTY_TEST_GUEST_LINK"])
        let link = try GuestLink.parse(text).get()
        let backend = LiveMacBackend(host: try MacHost(link.host))

        #expect(try await backend.guestCheck(link: link) == .ok)

        let wire = try await backend.openGuestSignal(link: link)
        try await wire.send(.text(Self.viewerHello))
        // The first two server messages: the hello (a guest starts with no rights), then the admission state.
        let texts = try await withThrowingTaskGroup(of: [String].self) { group in
            group.addTask {
                var seen: [String] = []
                for try await event in wire.events {
                    if case .message(.text(let text)) = event { seen.append(text) }
                    if seen.count == 2 { break }
                }
                return seen
            }
            group.addTask {
                try await Task.sleep(for: .seconds(10))
                return []
            }
            let seen = try await group.next() ?? []
            group.cancelAll()
            return seen
        }
        await wire.close()
        let first = texts.map(Self.object)

        print("GUEST types=\(first.map { $0["type"] as? String ?? "?" })")
        try #require(first.count == 2)
        #expect(first[0]["type"] as? String == "hello")
        let rights = try #require(first[0]["rights"] as? [String: Bool])
        #expect(!rights.isEmpty && rights.values.allSatisfy { !$0 })
        #expect(first[1]["type"] as? String == "admission")
    }
}
