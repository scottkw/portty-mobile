import Foundation

public enum HostSource: String, Sendable, Equatable, Codable {
    case typed, tailscale
}

/// Session id and name only: no capability, token or secret ever enters the cache.
public struct CachedSession: Sendable, Equatable, Codable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct HostRecord: Sendable, Equatable, Codable {
    public let fqdn: String
    public let source: HostSource
    public let lastState: HostState?
    /// The Mac has answered as Portty at least once; picks the refused-connection copy (`isHedged`).
    public let seenPortty: Bool
    public let desktopAlways: Bool
    public let sessions: [CachedSession]

    public init(fqdn: String, source: HostSource, lastState: HostState?, seenPortty: Bool, desktopAlways: Bool, sessions: [CachedSession]) {
        self.fqdn = fqdn
        self.source = source
        self.lastState = lastState
        self.seenPortty = seenPortty
        self.desktopAlways = desktopAlways
        self.sessions = sessions
    }

    /// An unknown `lastState` (a case from a newer build) reads as nil rather than failing the whole cache, which
    /// holds the only copy of the typed Macs (WR-04).
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fqdn = try c.decode(String.self, forKey: .fqdn)
        source = try c.decode(HostSource.self, forKey: .source)
        lastState = try? c.decodeIfPresent(HostState.self, forKey: .lastState)
        seenPortty = try c.decode(Bool.self, forKey: .seenPortty)
        desktopAlways = try c.decode(Bool.self, forKey: .desktopAlways)
        sessions = try c.decode([CachedSession].self, forKey: .sessions)
    }

    /// The first DNS label.
    public var displayName: String {
        String(fqdn.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    }

    /// By display name, then FQDN, both case-insensitively; equal keys keep their input order.
    public static func sortedForDisplay(_ records: [HostRecord]) -> [HostRecord] {
        records.enumerated().sorted { a, b in
            let keyA = (a.element.displayName.lowercased(), a.element.fqdn.lowercased(), a.offset)
            let keyB = (b.element.displayName.lowercased(), b.element.fqdn.lowercased(), b.offset)
            return keyA < keyB
        }.map(\.element)
    }
}

public enum HostCacheError: Error, Equatable, Sendable {
    case unsupportedVersion(Int)
    case malformed
}

/// The host list as of the last refresh, so a relaunch can show Macs before the network answers.
/// `refreshedAt` lives inside the JSON so nothing reads file timestamps (RESEARCH Pitfall 10, required-reason API).
public struct HostCache: Sendable, Equatable, Codable {
    public static let currentVersion = 1

    public let version: Int
    public let refreshedAt: Date?
    public let hosts: [HostRecord]

    public init(refreshedAt: Date?, hosts: [HostRecord]) {
        version = Self.currentVersion
        self.refreshedAt = refreshedAt
        self.hosts = hosts
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    private struct VersionOnly: Decodable {
        let version: Int
    }

    public static func decode(_ data: Data) throws -> HostCache {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let found = try? decoder.decode(VersionOnly.self, from: data) else { throw HostCacheError.malformed }
        guard found.version == currentVersion else { throw HostCacheError.unsupportedVersion(found.version) }
        guard let cache = try? decoder.decode(HostCache.self, from: data) else { throw HostCacheError.malformed }
        return cache
    }
}
