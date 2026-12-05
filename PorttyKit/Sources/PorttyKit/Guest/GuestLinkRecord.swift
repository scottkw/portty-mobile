import Foundation

/// One saved guest link as it sits in the Keychain: the stored-data format the app's GuestLinkStore and the share
/// extension (plan 05-17) both read and write, so later versions must keep reading it (CONTEXT D-18).
/// The value is JSON `{"v":1,"host","port","cap","savedAt","openedAt"}` with ISO 8601 dates; the Keychain account is `id`.
public struct GuestLinkRecord: Sendable, Equatable, Identifiable, CustomStringConvertible {
    /// kSecAttrService of every guest item, recents and the pending one alike.
    public static let service = "app.portty.mobile.guestlinks"
    /// kSecAttrAccount of the single link the share extension saved and the user has not connected yet.
    public static let pendingAccount = "pending"
    /// The shared access group is `<team prefix>.` + this; the team ID is read at run time, never written in source.
    public static let groupSuffix = "app.portty.mobile.shared"
    public static let maxRecents = 20
    public static let version = 1

    public enum DecodeError: Error, Equatable, Sendable {
        case notJSON
        case missingField(String)
        case unknownVersion
        case badDate(String)
        case invalidLink(GuestLinkError)
    }

    /// The Keychain account.
    public let id: String
    public let link: GuestLink
    public let savedAt: Date
    public let openedAt: Date

    public var host: String { link.host }
    public var port: Int { link.port }

    /// Dates keep whole seconds, the precision they are stored with, so a record reads back equal to what was saved.
    public init(id: String, link: GuestLink, savedAt: Date, openedAt: Date) {
        self.id = id
        self.link = link
        self.savedAt = Self.wholeSeconds(savedAt)
        self.openedAt = Self.wholeSeconds(openedAt)
    }

    public var description: String { "GuestLinkRecord(\(host):\(port))" }

    public func encoded() throws -> Data {
        let object: [String: Any] = [
            "v": Self.version, "host": host, "port": port, "cap": link.capability.token,
            "savedAt": savedAt.formatted(.iso8601), "openedAt": openedAt.formatted(.iso8601),
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// Anything unknown or incomplete throws: a silent default would hide a lost or tampered link. The parts are
    /// rebuilt into a URL and re-validated by GuestLink.parse, because another process (the extension) may have written them.
    public static func decode(_ data: Data, id: String) throws -> GuestLinkRecord {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw DecodeError.notJSON }
        guard let version = object["v"] as? Int else { throw DecodeError.missingField("v") }
        guard version == Self.version else { throw DecodeError.unknownVersion }
        guard let host = object["host"] as? String else { throw DecodeError.missingField("host") }
        guard let port = object["port"] as? Int else { throw DecodeError.missingField("port") }
        guard let cap = object["cap"] as? String else { throw DecodeError.missingField("cap") }
        let savedAt = try date(object, "savedAt")
        let openedAt = try date(object, "openedAt")

        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host
        parts.port = port
        parts.path = "/desktop/guest/"
        parts.queryItems = [URLQueryItem(name: "cap", value: cap)]
        // A host or port URLComponents refuses still goes through parse, which reports why.
        switch GuestLink.parse(parts.string ?? "https://\(host):\(port)/desktop/guest/") {
        case .success(let link):
            return GuestLinkRecord(id: id, link: link, savedAt: savedAt, openedAt: openedAt)
        case .failure(let error):
            throw DecodeError.invalidLink(error)
        }
    }

    private static func date(_ object: [String: Any], _ key: String) throws -> Date {
        guard let text = object[key] as? String else { throw DecodeError.missingField(key) }
        guard let date = try? Date(text, strategy: .iso8601) else { throw DecodeError.badDate(key) }
        return date
    }

    private static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
}
