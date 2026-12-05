import Foundation
import Testing
@testable import PorttyKit

/// Every accept and reject rule of a Share Desktop link (GUEST-01, CONTEXT D-11, threat T-05-04/T-05-05). Realistic
/// MagicDNS names live only in this test target.
@Suite("GuestLinkTests")
struct GuestLinkTests {
    /// The Mac's guest token alphabet: base64url payload, a dot, base64url signature (desktopguesttoken.go), plus `~`.
    static let token = "abc.DEF-1_~"
    static let base = "https://studio.tail1234.ts.net:7444"

    static let acceptRows: [(text: String, host: String, port: Int)] = [
        ("\(base)/desktop/guest/?cap=\(token)", "studio.tail1234.ts.net", 7444),
        ("\(base)/desktop/guest?cap=\(token)", "studio.tail1234.ts.net", 7444),
        ("HTTPS://Studio.TAIL1234.ts.NET:7444/desktop/guest/?cap=\(token)", "studio.tail1234.ts.net", 7444),
        ("  \t\(base)/desktop/guest/?cap=\(token)\n ", "studio.tail1234.ts.net", 7444),
        ("https://my-mac.tailnet.ts.net:1/desktop/guest/?cap=\(token)", "my-mac.tailnet.ts.net", 1),
        ("https://a.b.c.ts.net:65535/desktop/guest/?cap=\(token)", "a.b.c.ts.net", 65535),
        ("https://\(String(repeating: "a", count: 63)).tailnet.ts.net:7444/desktop/guest/?cap=\(token)",
         "\(String(repeating: "a", count: 63)).tailnet.ts.net", 7444),
        ("\(base)/desktop/guest/?cap=\(String(repeating: "x", count: 2048))", "studio.tail1234.ts.net", 7444),
    ]

    @Test(arguments: acceptRows)
    func accepts(row: (text: String, host: String, port: Int)) throws {
        let link = try GuestLink.parse(row.text).get()
        #expect(link.host == row.host)
        #expect(link.port == row.port)
        #expect(link.origin == "https://\(row.host):\(row.port)")
    }

    @Test func buildsOriginAndURLsFromTheValidatedParts() throws {
        let link = try GuestLink.parse("  HTTPS://Studio.tail1234.ts.net:7444/desktop/guest?cap=\(Self.token)\n").get()
        #expect(link.displayName == "studio")
        #expect(link.origin == "https://studio.tail1234.ts.net:7444")
        // Unreserved characters need no escape, so this matches the page's encodeURIComponent byte for byte.
        #expect(link.signalURL.absoluteString == "wss://studio.tail1234.ts.net:7444/desktop/guest/ws?cap=\(Self.token)")
        #expect(link.checkURL.absoluteString == "https://studio.tail1234.ts.net:7444/desktop/guest/check?cap=\(Self.token)")
        #expect(link.capability.token == Self.token)
    }

    @Test func printedFormsShowNeitherTokenNorCap() throws {
        let link = try GuestLink.parse("\(Self.base)/desktop/guest/?cap=PLANTED-GUEST-TOKEN-41b7").get()
        let mirror = "\(Mirror(reflecting: link).children.map { $0 })"
        for printed in [String(describing: link), String(reflecting: link), "\(link)", mirror] {
            #expect(!printed.contains("PLANTED-GUEST-TOKEN-41b7"))
            #expect(!printed.lowercased().contains("cap"))
        }
        #expect(String(describing: link) == "GuestLink(studio.tail1234.ts.net:7444)")
    }

    static let longLabel = String(repeating: "a", count: 64)
    static let longHost = (0..<4).map { _ in String(repeating: "b", count: 62) }.joined(separator: ".") + ".ts.net"

    static let rejectRows: [(text: String, error: GuestLinkError)] = [
        // Scheme
        ("http://studio.tail1234.ts.net:7444/desktop/guest/?cap=t", .notHTTPS),
        ("wss://studio.tail1234.ts.net:7444/desktop/guest/?cap=t", .notHTTPS),
        ("studio.tail1234.ts.net:7444/desktop/guest/?cap=t", .malformed),
        // Host: label-based suffix, never a substring
        ("https://evil.ts.net.example.com:7444/desktop/guest/?cap=t", .badHost),
        ("https://studio.example.com:7444/desktop/guest/?cap=t", .badHost),
        ("https://studio.ts.net:7444/desktop/guest/?cap=t", .badHost),
        ("https://tail1234.ts.net:7444/desktop/guest/?cap=t", .badHost),
        ("https://studio.tail1234.ts.net.:7444/desktop/guest/?cap=t", .badHost),
        ("https://stu_dio.tail1234.ts.net:7444/desktop/guest/?cap=t", .badHost),
        ("https://stu%64io.tail1234.ts.net:7444/desktop/guest/?cap=t", .badHost),
        ("https://studio..tail1234.ts.net:7444/desktop/guest/?cap=t", .badHost),
        ("https://\(longLabel).tail1234.ts.net:7444/desktop/guest/?cap=t", .badHost),
        ("https://\(longHost):7444/desktop/guest/?cap=t", .badHost),
        ("https://100.64.0.1:7444/desktop/guest/?cap=t", .badHost),
        // Port: explicit, 1 to 65535
        ("https://studio.tail1234.ts.net/desktop/guest/?cap=t", .missingPort),
        ("https://studio.tail1234.ts.net:0/desktop/guest/?cap=t", .missingPort),
        ("https://studio.tail1234.ts.net:70000/desktop/guest/?cap=t", .missingPort),
        // Path
        ("https://studio.tail1234.ts.net:7444/desktop/?cap=t", .badPath),
        ("https://studio.tail1234.ts.net:7444/desktop/guest/ws?cap=t", .badPath),
        ("https://studio.tail1234.ts.net:7444/desktop/guest//?cap=t", .badPath),
        ("https://studio.tail1234.ts.net:7444?cap=t", .badPath),
        // Cap: exactly one, non-empty, unreserved characters only, at most 2048
        ("https://studio.tail1234.ts.net:7444/desktop/guest/", .missingCap),
        ("https://studio.tail1234.ts.net:7444/desktop/guest/?cap=", .missingCap),
        ("https://studio.tail1234.ts.net:7444/desktop/guest/?cap", .missingCap),
        ("https://studio.tail1234.ts.net:7444/desktop/guest/?cap=a&cap=b", .missingCap),
        ("https://studio.tail1234.ts.net:7444/desktop/guest/?cap=a%25b", .missingCap),
        ("https://studio.tail1234.ts.net:7444/desktop/guest/?cap=a%20b", .missingCap),
        ("https://studio.tail1234.ts.net:7444/desktop/guest/?cap=a+b", .missingCap),
        ("https://studio.tail1234.ts.net:7444/desktop/guest/?cap=\(String(repeating: "x", count: 2049))", .missingCap),
        // Userinfo, fragment, embedded control characters, not a link
        ("https://user:pass@studio.tail1234.ts.net:7444/desktop/guest/?cap=t", .malformed),
        ("https://user@studio.tail1234.ts.net:7444/desktop/guest/?cap=t", .malformed),
        ("https://studio.tail1234.ts.net:7444/desktop/guest/?cap=t#frag", .malformed),
        ("https://studio.tail1234.ts.net:7444/desktop/guest/?cap=t#", .malformed),
        ("https://studio.tail1234.ts.net:7444/desktop/guest/?cap=t\nhttps://other", .malformed),
        ("https://studio.tail1234.ts.net:7444/desk\ntop/guest/?cap=t", .malformed),
        ("not a link", .malformed),
        ("", .malformed),
    ]

    @Test(arguments: rejectRows)
    func rejects(row: (text: String, error: GuestLinkError)) {
        #expect(throws: row.error) { try GuestLink.parse(row.text).get() }
    }
}
