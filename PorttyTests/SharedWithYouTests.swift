#if GUEST_LINKS
import Foundation
import PorttyKit
import Testing
@testable import Portty

/// Shared with You row copy (UI-SPEC "Recent guest links"): the opened line, the VoiceOver label, and no token.
@Suite("SharedWithYouTests")
struct SharedWithYouTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    static func date(_ text: String) -> Date { try! Date(text, strategy: .iso8601) }

    static let now = date("2026-12-05T10:00:00Z")

    @Test(arguments: [
        ("2026-12-05T00:00:01Z", "Opened today"),
        ("2026-12-04T23:59:59Z", "Opened yesterday"),
        ("2026-12-03T12:00:00Z", "Opened 3 Dec"),
        ("2026-01-01T00:00:00Z", "Opened 1 Jan"),
        ("2025-12-03T12:00:00Z", "Opened 3 Dec 2025"),
    ])
    func openedLine(opened: String, expected: String) {
        #expect(SharedWithYouSection.openedLine(for: Self.date(opened), now: Self.now, calendar: Self.calendar) == expected)
    }

    @Test func rowTextNeverHoldsTheToken() throws {
        let token = "secret-token-0123"
        let link = try GuestLink.parse("https://my-mac.tailnet.ts.net:7444/desktop/guest/?cap=\(token)").get()
        let record = GuestLinkRecord(id: "id", link: link, savedAt: Self.now, openedAt: Self.now)
        let label = SharedWithYouSection.accessibilityLabel(for: record, now: Self.now, calendar: Self.calendar)
        #expect(label == "my-mac, guest link, opened today")
        for text in [label, record.link.displayName, SharedWithYouSection.openedLine(for: record.openedAt, now: Self.now, calendar: Self.calendar),
                     String(describing: record)] {
            #expect(!text.contains(token))
            #expect(!text.contains("cap="))
        }
    }
}
#endif
