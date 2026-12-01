import Foundation
import PorttyKit
import Security

/// The device's one Tailscale credential as a generic password: this device only, after first unlock, never
/// synchronized (CONTEXT Keychain decision, SEC-01). One account per kind; the value is a JSON object built field
/// by field here, the only place a credential is serialized. Nothing in this file logs a value.
final class KeychainCredentialStore: CredentialStore, @unchecked Sendable {
    private static let oauthAccount = "oauthClient"
    private static let apiKeyAccount = "apiKey"

    private let service: String

    init(service: String = "app.portty.mobile.tailscale") {
        self.service = service
    }

    func load() throws -> StoredCredential? {
        var query = baseQuery()
        query[kSecMatchLimit] = kSecMatchLimitAll
        query[kSecReturnAttributes] = true
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Self.error(status) }
        guard let items = result as? [[String: Any]] else { throw CredentialStoreError.failure(errSecDecode) }

        let ours = items.filter { [Self.oauthAccount, Self.apiKeyAccount].contains($0[kSecAttrAccount as String] as? String) }
        // Both kinds exist only if a save was interrupted between its write and its delete: the newer one wins.
        let sorted = ours.sorted {
            ($0[kSecAttrModificationDate as String] as? Date ?? .distantPast) > ($1[kSecAttrModificationDate as String] as? Date ?? .distantPast)
        }
        guard let newest = sorted.first, let account = newest[kSecAttrAccount as String] as? String else { return nil }
        for stale in sorted.dropFirst() {
            if let staleAccount = stale[kSecAttrAccount as String] as? String { try deleteItem(account: staleAccount) }
        }
        guard let data = newest[kSecValueData as String] as? Data else { throw CredentialStoreError.failure(errSecDecode) }
        return try Self.decode(data, account: account)
    }

    /// Writes the new kind first, then deletes the other, so a replacement never leaves the device with no credential.
    func save(_ stored: StoredCredential) throws {
        let account = stored.credential.kind == .oauthClient ? Self.oauthAccount : Self.apiKeyAccount
        let data = try Self.encode(stored)
        var add = baseQuery()
        add[kSecAttrAccount] = account
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecValueData] = data
        var status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            var match = baseQuery()
            match[kSecAttrAccount] = account
            let update: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
            status = SecItemUpdate(match as CFDictionary, update as CFDictionary)
        }
        guard status == errSecSuccess else { throw Self.error(status) }
        try deleteItem(account: account == Self.oauthAccount ? Self.apiKeyAccount : Self.oauthAccount)
    }

    func delete() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status) }
    }

    // MARK: Helpers

    private func baseQuery() -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrSynchronizable: false]
    }

    private func deleteItem(account: String) throws {
        var query = baseQuery()
        query[kSecAttrAccount] = account
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status) }
    }

    /// A locked device is transient, never "key expired" (RESEARCH Pitfall 9).
    private static func error(_ status: OSStatus) -> CredentialStoreError {
        status == errSecInteractionNotAllowed ? .locked : .failure(status)
    }

    private static func encode(_ stored: StoredCredential) throws -> Data {
        var object: [String: String] = [:]
        switch stored.credential {
        case .oauthClient(let id, let secret):
            object["clientId"] = id
            object["clientSecret"] = secret
        case .apiKey(let key):
            object["key"] = key
        }
        // Whole seconds: the API's expiry and a typed number of days need no more.
        if let expiresAt = stored.expiresAt { object["expiresAt"] = expiresAt.formatted(.iso8601) }
        if let source = stored.expirySource { object["expirySource"] = source.rawValue }
        return try JSONSerialization.data(withJSONObject: object)
    }

    /// A stored value that does not decode throws: a silent nil would look like "no credential" and lose it.
    private static func decode(_ data: Data, account: String) throws -> StoredCredential {
        let bad = CredentialStoreError.failure(errSecDecode)
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] else { throw bad }
        let credential: TailscaleCredential
        if account == oauthAccount {
            guard let id = object["clientId"], let secret = object["clientSecret"] else { throw bad }
            credential = .oauthClient(id: id, secret: secret)
        } else {
            guard let key = object["key"] else { throw bad }
            credential = .apiKey(key)
        }
        var expiresAt: Date?
        if let text = object["expiresAt"] {
            guard let date = try? Date(text, strategy: .iso8601) else { throw bad }
            expiresAt = date
        }
        var source: ExpirySource?
        if let raw = object["expirySource"] {
            guard let parsed = ExpirySource(rawValue: raw) else { throw bad }
            source = parsed
        }
        return StoredCredential(credential: credential, expiresAt: expiresAt, expirySource: source)
    }
}
