import Foundation

/// What a window shows: one Mac's session or its desktop (CONTEXT D-03). iOS persists the encoded form in scene
/// sessions and, later, Home Screen items, so it holds only the version, the host name, the kind and the session id:
/// never a capability, token, URL or terminal content.
public struct SurfaceRef: Codable, Hashable, Sendable {
    public static let currentVersion = 1
    public static let maxSessionIDLength = 128

    public enum Kind: Hashable, Sendable {
        case session(id: String)
        case desktop
    }

    public let host: MacHost
    public let kind: Kind

    public init(host: MacHost, kind: Kind) {
        self.host = host
        self.kind = kind
    }

    private enum CodingKeys: String, CodingKey {
        case v, host, kind, sessionID
    }

    /// Restored data is untrusted: an unknown version, an invalid host or a bad session id throws.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decode(Int.self, forKey: .v)
        guard version == Self.currentVersion else {
            throw DecodingError.dataCorruptedError(forKey: .v, in: c, debugDescription: "unsupported version \(version)")
        }
        host = try MacHost(c.decode(String.self, forKey: .host))
        switch try c.decode(String.self, forKey: .kind) {
        case "desktop":
            kind = .desktop
        case "session":
            let id = try c.decode(String.self, forKey: .sessionID)
            guard !id.isEmpty, id.count <= Self.maxSessionIDLength else {
                throw DecodingError.dataCorruptedError(forKey: .sessionID, in: c, debugDescription: "bad session id")
            }
            kind = .session(id: id)
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "unknown kind \(other)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .v)
        try c.encode(host.fqdn, forKey: .host)
        switch kind {
        case .session(let id):
            try c.encode("session", forKey: .kind)
            try c.encode(id, forKey: .sessionID)
        case .desktop:
            try c.encode("desktop", forKey: .kind)
        }
    }

    /// For carriers that take bytes (quick-action userInfo, the last surface): nil for anything unreadable.
    public static func decode(_ data: Data) -> SurfaceRef? {
        try? JSONDecoder().decode(SurfaceRef.self, from: data)
    }

    public func encoded() -> Data {
        // Strings and an Int in a keyed container: encoding cannot fail.
        try! JSONEncoder().encode(self)
    }
}

/// The scene value of one window. The nonce exists because `WindowGroup(for:)` focuses an existing window for an
/// equal value, so two viewers of one session need distinct values (CONTEXT D-02, RESEARCH Pattern 1).
public struct WindowValue: Codable, Hashable, Sendable {
    public static let currentVersion = 1

    public let id: UUID
    public var surface: SurfaceRef?

    public init(id: UUID = UUID(), surface: SurfaceRef? = nil) {
        self.id = id
        self.surface = surface
    }

    private enum CodingKeys: String, CodingKey {
        case v, id, surface
    }

    /// Never throws: a window whose restored value is unreadable opens empty instead of failing the scene.
    public init(from decoder: any Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        id = (try? c?.decode(UUID.self, forKey: .id)) ?? UUID()
        let version = try? c?.decode(Int.self, forKey: .v)
        surface = version == Self.currentVersion ? (try? c?.decodeIfPresent(SurfaceRef.self, forKey: .surface)) ?? nil : nil
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .v)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(surface, forKey: .surface)
    }
}
