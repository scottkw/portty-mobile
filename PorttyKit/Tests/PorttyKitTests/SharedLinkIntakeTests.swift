import Foundation
import Testing
@testable import PorttyKit

/// What the share extension does with a shared URL or text (GUEST-01, UI-SPEC: the first URL in the shared item
/// decides). Realistic MagicDNS names live only in this test target.
@Suite("SharedLinkIntakeTests")
struct SharedLinkIntakeTests {
    static let link = "https://studio.tail1234.ts.net:7444/desktop/guest/?cap=eyJ2IjoxfQ.sig-Abc_9"
    static let otherLink = "https://laptop.tail1234.ts.net:7444/desktop/guest/?cap=abc.DEF-1_~"

    @Test func validGuestURLIsTheLink() throws {
        let link = try SharedLinkIntake.from(url: #require(URL(string: Self.link))).get()
        #expect(link == (try GuestLink.parse(Self.link).get()))
    }

    @Test(arguments: ["https://example.com", "https://studio.tail1234.ts.net:7444/desktop/?cap=x", "file:///tmp/a"])
    func otherURLIsNotAGuestLink(text: String) throws {
        #expect(SharedLinkIntake.from(url: try #require(URL(string: text))) == .failure(.notGuestLink))
    }

    static let textRows: [(text: String, host: String)] = [
        ("Join me: \(link) thanks", "studio.tail1234.ts.net"),
        ("\(link)", "studio.tail1234.ts.net"),
        ("Watch my Mac:\n\(link).\n", "studio.tail1234.ts.net"),
        ("(\(otherLink))", "laptop.tail1234.ts.net"),
        ("First \(link) then \(otherLink)", "studio.tail1234.ts.net"),
    ]

    @Test(arguments: textRows)
    func linkInTextIsFound(row: (text: String, host: String)) throws {
        let link = try SharedLinkIntake.from(text: row.text).get()
        #expect(link.host == row.host)
        #expect(link.port == 7444)
    }

    @Test func tokenSurvivesDetection() throws {
        let link = try SharedLinkIntake.from(text: "Join me: \(Self.link) thanks").get()
        #expect(link.capability.token == "eyJ2IjoxfQ.sig-Abc_9")
    }

    /// 05-REVIEW IN-02: a link wrapped across lines (Notes, Mail) reads whole, as it does in the app's paste sheet.
    @Test func wrappedLinkReadsWhole() throws {
        let wrapped = "Join me: https://studio.tail1234.ts.net:7444/desktop/gu\nest/?cap=eyJ2Ijox\r\nfQ.sig-Abc_9 thanks"
        let link = try SharedLinkIntake.from(text: wrapped).get()
        #expect(link == (try GuestLink.parse(Self.link).get()))
    }

    @Test(arguments: ["no link here", "", "   \n"])
    func textWithoutAURLIsNoLink(text: String) {
        #expect(SharedLinkIntake.from(text: text) == .failure(.noLink))
    }

    /// The first URL decides: a guest link after another URL is not picked out of the text.
    @Test(arguments: ["See https://example.com and \(link)", "Docs at https://portty.app"])
    func firstURLNotAGuestLinkIsNotAGuestLink(text: String) {
        #expect(SharedLinkIntake.from(text: text) == .failure(.notGuestLink))
    }
}
