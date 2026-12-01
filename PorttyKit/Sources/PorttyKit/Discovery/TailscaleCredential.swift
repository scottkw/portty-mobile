import Foundation

/// The device's one Tailscale credential. Deliberately not Codable: only the Keychain store (plan 02-08)
/// serializes it, field by field, so it cannot reach the host cache, the defaults database or a log by accident.
/// Printing it shows only the kind and the secret's length.
public enum TailscaleCredential: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    case oauthClient(id: String, secret: String)
    case apiKey(String)

    public enum Kind: String, Sendable {
        case oauthClient, apiKey
    }

    public var kind: Kind {
        switch self {
        case .oauthClient: .oauthClient
        case .apiKey: .apiKey
        }
    }

    /// Last 4 characters of an OAuth client id, for Settings. nil for an API key.
    public var clientIDSuffix: String? {
        switch self {
        case .oauthClient(let id, _): String(id.suffix(4))
        case .apiKey: nil
        }
    }

    private var secretLength: Int {
        switch self {
        case .oauthClient(_, let secret): secret.count
        case .apiKey(let key): key.count
        }
    }

    public var description: String { "TailscaleCredential(\(kind.rawValue), length: \(secretLength))" }
    public var debugDescription: String { description }
}

public enum ExpirySource: String, Sendable {
    /// Read from the key lookup (02-SPIKE-RESULTS A2).
    case lookup
    /// Typed by the user as days chosen, when the lookup is not available at runtime.
    case manual
}

public struct StoredCredential: Sendable, Equatable {
    public let credential: TailscaleCredential
    public let expiresAt: Date?
    public let expirySource: ExpirySource?

    public init(credential: TailscaleCredential, expiresAt: Date?, expirySource: ExpirySource?) {
        self.credential = credential
        self.expiresAt = expiresAt
        self.expirySource = expirySource
    }
}

public enum KeyExpiry {
    public enum Status: Equatable, Sendable {
        case ok(Int)
        case expiringSoon(Int)
        case expired
    }

    /// Calendar days from the start of today to the start of the expiry day, never below 0.
    public static func daysLeft(expiresAt: Date, now: Date, calendar: Calendar) -> Int {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: expiresAt)).day ?? 0
        return max(0, days)
    }

    /// Expired at or after the expiry instant; a warning at 7 calendar days or fewer.
    public static func status(expiresAt: Date, now: Date, calendar: Calendar) -> Status {
        if now >= expiresAt { return .expired }
        let days = daysLeft(expiresAt: expiresAt, now: now, calendar: calendar)
        return days <= 7 ? .expiringSoon(days) : .ok(days)
    }

    /// `tskey-api-<id>-<secret>` yields `<id>` (02-SPIKE-RESULTS A1, measured: the parsed id equals the key
    /// response's `id`). Any other shape is nil.
    public static func apiKeyID(_ key: String) -> String? {
        let prefix = "tskey-api-"
        guard key.hasPrefix(prefix) else { return nil }
        let rest = key.dropFirst(prefix.count)
        guard let dash = rest.firstIndex(of: "-"), dash != rest.startIndex, rest.index(after: dash) != rest.endIndex else { return nil }
        return String(rest[rest.startIndex..<dash])
    }
}

/// `save` replaces any stored credential, including one of the other kind (one credential per device).
public protocol CredentialStore: Sendable {
    func load() throws -> StoredCredential?
    func save(_ stored: StoredCredential) throws
    func delete() throws
}

public enum CredentialStoreError: Error, Equatable, Sendable {
    /// The device is locked: transient, never "key expired" (RESEARCH Pitfall 9).
    case locked
    case failure(Int32)
}

/// For tests and Demo Mode.
public final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: StoredCredential?

    public init() {}

    public func load() throws -> StoredCredential? {
        lock.withLock { stored }
    }

    public func save(_ new: StoredCredential) throws {
        lock.withLock { stored = new }
    }

    public func delete() throws {
        lock.withLock { stored = nil }
    }
}
