import Foundation
import Testing
@testable import PorttyKit

@Suite("GuestLinkRecordTests")
struct GuestLinkRecordTests {
    static let token = "Zx9-secret_token.42~"
    static let link = try! GuestLink.parse("https://studio.tail1234.ts.net:7444/desktop/guest/?cap=\(token)").get()
    static let saved = Date(timeIntervalSince1970: 1_800_000_000)
    static let opened = Date(timeIntervalSince1970: 1_800_086_400)
    static let record = GuestLinkRecord(id: "acct-1", link: link, savedAt: saved, openedAt: opened)

    static func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func data(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    @Test func encodesVersionOneFields() throws {
        let object = try Self.object(Self.record.encoded())
        #expect(Set(object.keys) == ["v", "host", "port", "cap", "savedAt", "openedAt"])
        #expect(object["v"] as? Int == 1)
        #expect(object["host"] as? String == "studio.tail1234.ts.net")
        #expect(object["port"] as? Int == 7444)
        #expect(object["cap"] as? String == Self.token)
        #expect(object["savedAt"] as? String == "2027-01-15T08:00:00Z")
        #expect(object["openedAt"] as? String == "2027-01-16T08:00:00Z")
    }

    @Test func roundTrips() throws {
        let decoded = try GuestLinkRecord.decode(Self.record.encoded(), id: "acct-1")
        #expect(decoded == Self.record)
        #expect(decoded.link == Self.link)
        #expect(decoded.link.capability.token == Self.token)
    }

    @Test func subSecondDatesStillRoundTrip() throws {
        let record = GuestLinkRecord(id: "a", link: Self.link, savedAt: Self.saved.addingTimeInterval(0.75),
                                     openedAt: Self.opened.addingTimeInterval(0.25))
        #expect(try GuestLinkRecord.decode(record.encoded(), id: "a") == record)
    }

    @Test(arguments: ["v", "host", "port", "cap", "savedAt", "openedAt"])
    func missingFieldThrows(field: String) throws {
        var object = try Self.object(Self.record.encoded())
        object.removeValue(forKey: field)
        #expect(throws: GuestLinkRecord.DecodeError.self) { try GuestLinkRecord.decode(Self.data(object), id: "a") }
    }

    @Test(arguments: [0, 2])
    func otherVersionThrows(version: Int) throws {
        var object = try Self.object(Self.record.encoded())
        object["v"] = version
        #expect(throws: GuestLinkRecord.DecodeError.unknownVersion) { try GuestLinkRecord.decode(Self.data(object), id: "a") }
    }

    @Test func badDateThrows() throws {
        var object = try Self.object(Self.record.encoded())
        object["openedAt"] = "yesterday"
        #expect(throws: GuestLinkRecord.DecodeError.badDate("openedAt")) { try GuestLinkRecord.decode(Self.data(object), id: "a") }
    }

    @Test func notJSONThrows() {
        #expect(throws: GuestLinkRecord.DecodeError.notJSON) { try GuestLinkRecord.decode(Data([0xff, 0x00]), id: "a") }
    }

    /// Stored parts go back through GuestLink.parse: a tampered host, port or token never becomes a link.
    @Test(arguments: [
        ("host", "evil.example.com", GuestLinkError.badHost),
        ("host", "tail1234.ts.net", GuestLinkError.badHost),
        ("host", "studio .tail1234.ts.net", GuestLinkError.malformed),
        ("port", "0", GuestLinkError.missingPort),
        ("port", "70000", GuestLinkError.missingPort),
        ("cap", "", GuestLinkError.missingCap),
        ("cap", "has space", GuestLinkError.missingCap),
        ("cap", "a&cap=b", GuestLinkError.missingCap),
    ])
    func invalidPartsThrow(field: String, value: String, expected: GuestLinkError) throws {
        var object = try Self.object(Self.record.encoded())
        object[field] = field == "port" ? Int(value)! as Any : value
        #expect(throws: GuestLinkRecord.DecodeError.invalidLink(expected)) { try GuestLinkRecord.decode(Self.data(object), id: "a") }
    }

    @Test func descriptionHidesToken() {
        for text in [String(describing: Self.record), String(reflecting: Self.record), "\(Self.record)"] {
            #expect(!text.contains(Self.token))
            #expect(!text.contains("cap"))
            #expect(text.contains("studio.tail1234.ts.net:7444"))
        }
    }

    @Test func layoutConstants() {
        #expect(GuestLinkRecord.service == "app.portty.mobile.guestlinks")
        #expect(GuestLinkRecord.pendingAccount == "pending")
        #expect(GuestLinkRecord.groupSuffix == "app.portty.mobile.shared")
        #expect(GuestLinkRecord.maxRecents == 20)
    }
}
