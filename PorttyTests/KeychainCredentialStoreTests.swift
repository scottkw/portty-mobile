import Foundation
import PorttyKit
import Security
import Testing
@testable import Portty

/// The Simulator Keychain answers errSecMissingEntitlement (-34018) to a build without the application-identifier
/// entitlement, which CODE_SIGNING_ALLOWED=NO builds lack. CI signs ad hoc and sets TEST_RUNNER_REQUIRE_KEYCHAIN=1,
/// so there the suite always runs and a missing entitlement fails it instead of skipping.
private let keychainUsable: Bool = {
    if ProcessInfo.processInfo.environment["REQUIRE_KEYCHAIN"] == "1" { return true }
    let probe: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "app.portty.mobile.tests.probe"]
    return SecItemCopyMatching(probe as CFDictionary, nil) != errSecMissingEntitlement
}()

/// Hosted in the app, so this is the real Simulator Keychain. Each test uses its own service string and deletes
/// its items, so the app's real credential item is never touched.
@Suite("KeychainCredentialStoreTests", .enabled(if: keychainUsable, "unsigned build: run with CODE_SIGN_IDENTITY=- to use the Keychain"))
struct KeychainCredentialStoreTests {
    let service = "app.portty.mobile.tests.\(UUID().uuidString)"
    var store: KeychainCredentialStore { KeychainCredentialStore(service: service) }

    // Fake, format-only values.
    static let apiKey = StoredCredential(
        credential: .apiKey("tskey-api-kTEST1CNTRL-fakesecretfakesecret0123"),
        expiresAt: Date(timeIntervalSince1970: 1_796_000_000), expirySource: .lookup)
    static let oauth = StoredCredential(credential: .oauthClient(id: "kTESTclient", secret: "tskey-client-kTESTclient-fake"), expiresAt: nil, expirySource: nil)

    private func cleanUp() {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary)
    }

    private func attributes(account: String) -> [String: Any]? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
            kSecAttrSynchronizable: kSecAttrSynchronizableAny, kSecReturnAttributes: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? [String: Any]
    }

    /// Writes an item the way an interrupted save would leave it.
    private func addRaw(account: String, json: [String: String]) throws {
        let data = try JSONSerialization.data(withJSONObject: json)
        let add: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, kSecAttrSynchronizable: false, kSecValueData: data,
        ]
        #expect(SecItemAdd(add as CFDictionary, nil) == errSecSuccess)
    }

    @Test func emptyStoreLoadsNil() throws {
        defer { cleanUp() }
        #expect(try store.load() == nil)
    }

    @Test func apiKeyRoundTrips() throws {
        defer { cleanUp() }
        try store.save(Self.apiKey)
        #expect(try store.load() == Self.apiKey)
    }

    @Test func oauthClientReplacesAnAPIKey() throws {
        defer { cleanUp() }
        try store.save(Self.apiKey)
        try store.save(Self.oauth)
        #expect(try store.load() == Self.oauth)
        #expect(attributes(account: "apiKey") == nil)
    }

    @Test func savingTheSameKindAgainUpdatesInPlace() throws {
        defer { cleanUp() }
        try store.save(Self.oauth)
        let renewed = StoredCredential(credential: .oauthClient(id: "kTESTclient2", secret: "tskey-client-kTESTclient2-fake"), expiresAt: nil, expirySource: nil)
        try store.save(renewed)
        #expect(try store.load() == renewed)
    }

    @Test func itemIsThisDeviceOnlyAndNotSynchronizable() throws {
        defer { cleanUp() }
        try store.save(Self.apiKey)
        let attrs = try #require(attributes(account: "apiKey"))
        #expect(attrs[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        #expect((attrs[kSecAttrSynchronizable as String] as? NSNumber)?.boolValue != true)
    }

    @Test func deleteLeavesNothing() throws {
        defer { cleanUp() }
        try store.save(Self.oauth)
        try store.delete()
        #expect(try store.load() == nil)
        try store.delete()
    }

    @Test func interruptedReplacementKeepsTheNewerAndRemovesTheOther() throws {
        defer { cleanUp() }
        try addRaw(account: "apiKey", json: ["key": "tskey-api-kOLD-fakesecret"])
        // Modification dates have one-second resolution.
        Thread.sleep(forTimeInterval: 1.1)
        try addRaw(account: "oauthClient", json: ["clientId": "kTESTclient", "clientSecret": "tskey-client-kTESTclient-fake"])
        #expect(try store.load() == Self.oauth)
        #expect(attributes(account: "apiKey") == nil)
    }

    @Test func undecodableValueThrowsInsteadOfLookingEmpty() throws {
        defer { cleanUp() }
        try addRaw(account: "apiKey", json: ["unexpected": "x"])
        #expect(throws: CredentialStoreError.failure(errSecDecode)) { try store.load() }
    }
}
