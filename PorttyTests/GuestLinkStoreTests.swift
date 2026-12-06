#if GUEST_LINKS
import Foundation
import PorttyKit
import Security
import Testing
@testable import Portty

/// Same gate as KeychainCredentialStoreTests: an unsigned build has no entitlements at all; REQUIRE_KEYCHAIN=1 (set by
/// the ad hoc signed runs) makes a refused shared group fail the suite instead of skipping it.
private let keychainUsable: Bool = {
    if ProcessInfo.processInfo.environment["REQUIRE_KEYCHAIN"] == "1" { return true }
    return (try? GuestLinkStore.sharedGroup()) != nil
}()

/// Hosted in the app, so this is the real Simulator Keychain with the app's entitlements. Each test uses its own
/// service string and deletes its items, so saved guest links of the app itself are never touched.
@Suite("GuestLinkStoreTests", .enabled(if: keychainUsable, "unsigned build: run with CODE_SIGN_IDENTITY=- to use the Keychain"))
struct GuestLinkStoreTests {
    let service = "app.portty.mobile.tests.\(UUID().uuidString)"
    var store: GuestLinkStore { GuestLinkStore(service: service) }

    // Test-only links on the boundary-exempt example name.
    static func link(port: Int = 7444, token: String = "token-one") throws -> GuestLink {
        try GuestLink.parse("https://my-mac.tailnet.ts.net:\(port)/desktop/guest/?cap=\(token)").get()
    }

    private func cleanUp() {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                       kSecAttrSynchronizable: kSecAttrSynchronizableAny] as CFDictionary)
    }

    private func attributes(account: String, service: String? = nil) -> [String: Any]? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service ?? self.service, kSecAttrAccount: account,
            kSecAttrSynchronizable: kSecAttrSynchronizableAny, kSecReturnAttributes: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? [String: Any]
    }

    @Test func savedLinkReadsBackFromSharedGroup() throws {
        defer { cleanUp() }
        let link = try Self.link()
        let saved = try store.save(link, now: Date(timeIntervalSince1970: 1_800_000_000))
        let loaded = try store.loadAll()
        #expect(loaded == [saved])
        #expect(loaded.first?.link == link)
        #expect(loaded.first?.host == "my-mac.tailnet.ts.net")
        #expect(loaded.first?.port == 7444)
        let group = try GuestLinkStore.sharedGroup()
        #expect(group.hasSuffix(".app.portty.mobile.shared"))
        #expect(attributes(account: saved.id)?[kSecAttrAccessGroup as String] as? String == group)
    }

    @Test func emptyStoreLoadsEmpty() throws {
        defer { cleanUp() }
        #expect(try store.loadAll().isEmpty)
    }

    @Test func sameHostAndPortKeepsOneItem() throws {
        defer { cleanUp() }
        let first = try store.save(Self.link(token: "token-one"), now: Date(timeIntervalSince1970: 1_800_000_000))
        let second = try store.save(Self.link(token: "token-two"), now: Date(timeIntervalSince1970: 1_800_000_500))
        let loaded = try store.loadAll()
        #expect(loaded.count == 1)
        #expect(second.id == first.id)
        #expect(loaded.first?.link.capability.token == "token-two")
        #expect(loaded.first?.openedAt == Date(timeIntervalSince1970: 1_800_000_500))
        #expect(loaded.first?.savedAt == Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func differentPortIsASecondItem() throws {
        defer { cleanUp() }
        try store.save(Self.link(port: 7444))
        try store.save(Self.link(port: 7445))
        #expect(Set(try store.loadAll().map(\.port)) == [7444, 7445])
    }

    @Test func credentialAndGuestItemsUseDifferentGroups() throws {
        defer {
            cleanUp()
            try? KeychainCredentialStore(service: service + ".credential").delete()
        }
        let credentials = KeychainCredentialStore(service: service + ".credential")
        try credentials.save(StoredCredential(credential: .apiKey("tskey-api-kTEST1CNTRL-fakesecretfakesecret0123"),
                                              expiresAt: nil, expirySource: nil))
        let guest = try store.save(Self.link())
        let credentialGroup = try #require(attributes(account: "apiKey", service: service + ".credential")?[kSecAttrAccessGroup as String] as? String)
        let guestGroup = try #require(attributes(account: guest.id)?[kSecAttrAccessGroup as String] as? String)
        #expect(guestGroup == (try GuestLinkStore.sharedGroup()))
        #expect(credentialGroup != guestGroup)
        // The credential stays in the app's own (default) group: the team prefix plus the bundle ID.
        #expect(credentialGroup == guestGroup.replacingOccurrences(of: ".app.portty.mobile.shared", with: ".app.portty.mobile"))
    }

    @Test func loadAllIsNewestOpenedFirst() throws {
        defer { cleanUp() }
        try store.save(Self.link(port: 7001), now: Date(timeIntervalSince1970: 1_800_000_100))
        try store.save(Self.link(port: 7002), now: Date(timeIntervalSince1970: 1_800_000_300))
        try store.save(Self.link(port: 7003), now: Date(timeIntervalSince1970: 1_800_000_200))
        #expect(try store.loadAll().map(\.port) == [7002, 7003, 7001])
    }

    @Test func deleteRemovesOne() throws {
        defer { cleanUp() }
        let keep = try store.save(Self.link(port: 7444))
        let gone = try store.save(Self.link(port: 7445))
        try store.delete(id: gone.id)
        #expect(try store.loadAll() == [keep])
        try store.delete(id: gone.id)
    }

    @Test func corruptItemThrowsInsteadOfLookingEmpty() throws {
        defer { cleanUp() }
        try store.save(Self.link())
        let add: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: UUID().uuidString,
            kSecAttrAccessGroup: try GuestLinkStore.sharedGroup(), kSecAttrSynchronizable: false,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, kSecValueData: Data("{\"v\":2}".utf8),
        ]
        #expect(SecItemAdd(add as CFDictionary, nil) == errSecSuccess)
        #expect(throws: GuestLinkStoreError.unreadable) { try store.loadAll() }
    }

    @Test func pendingItemIsNotARecent() throws {
        defer { cleanUp() }
        let pending = GuestLinkRecord(id: GuestLinkRecord.pendingAccount, link: try Self.link(port: 7999), savedAt: Date(), openedAt: Date())
        let add: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: GuestLinkRecord.pendingAccount,
            kSecAttrAccessGroup: try GuestLinkStore.sharedGroup(), kSecAttrSynchronizable: false,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, kSecValueData: try pending.encoded(),
        ]
        #expect(SecItemAdd(add as CFDictionary, nil) == errSecSuccess)
        let recent = try store.save(Self.link(port: 7444))
        #expect(try store.loadAll() == [recent])
    }

    @Test func twentyFirstLinkDropsTheLeastRecentlyOpened() throws {
        defer { cleanUp() }
        // Re-opening 7001 leaves 7002 as the least recently opened when the 21st link arrives.
        for port in 7001...7020 { try store.save(Self.link(port: port), now: Date(timeIntervalSince1970: 1_800_000_000 + Double(port))) }
        try store.save(Self.link(port: 7001), now: Date(timeIntervalSince1970: 1_800_100_000))
        try store.save(Self.link(port: 7021), now: Date(timeIntervalSince1970: 1_800_200_000))
        let ports = try store.loadAll().map(\.port)
        #expect(ports.count == GuestLinkRecord.maxRecents)
        #expect(!ports.contains(7002))
        #expect(ports.prefix(2) == [7021, 7001])
    }

    @Test func savingASavedLinkMovesItToTheFront() throws {
        defer { cleanUp() }
        let first = try store.save(Self.link(port: 7001), now: Date(timeIntervalSince1970: 1_800_000_100))
        try store.save(Self.link(port: 7002), now: Date(timeIntervalSince1970: 1_800_000_200))
        let reopened = try store.save(first.link, now: Date(timeIntervalSince1970: 1_800_000_300))
        #expect(reopened.id == first.id)
        #expect(try store.loadAll().map(\.port) == [7001, 7002])
    }

    @Test func deleteAllKeepsPendingAndCredential() throws {
        defer {
            cleanUp()
            try? KeychainCredentialStore(service: service + ".credential").delete()
        }
        let credentials = KeychainCredentialStore(service: service + ".credential")
        try credentials.save(StoredCredential(credential: .apiKey("tskey-api-kTEST1CNTRL-fakesecretfakesecret0123"),
                                              expiresAt: nil, expirySource: nil))
        let pending = GuestLinkRecord(id: GuestLinkRecord.pendingAccount, link: try Self.link(port: 7999), savedAt: Date(), openedAt: Date())
        let add: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: GuestLinkRecord.pendingAccount,
            kSecAttrAccessGroup: try GuestLinkStore.sharedGroup(), kSecAttrSynchronizable: false,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, kSecValueData: try pending.encoded(),
        ]
        #expect(SecItemAdd(add as CFDictionary, nil) == errSecSuccess)
        try store.save(Self.link(port: 7444))
        try store.save(Self.link(port: 7445))
        try store.deleteAll()
        #expect(try store.loadAll().isEmpty)
        #expect(attributes(account: GuestLinkRecord.pendingAccount) != nil)
        #expect(try credentials.load() != nil)
        try store.deleteAll()
    }

    @Test func deleteAllClearsAnUnreadableItem() throws {
        defer { cleanUp() }
        let add: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: UUID().uuidString,
            kSecAttrAccessGroup: try GuestLinkStore.sharedGroup(), kSecAttrSynchronizable: false,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, kSecValueData: Data("{\"v\":2}".utf8),
        ]
        #expect(SecItemAdd(add as CFDictionary, nil) == errSecSuccess)
        try store.deleteAll()
        #expect(try store.loadAll().isEmpty)
    }

    @Test func itemIsThisDeviceOnlyAndNotSynchronizable() throws {
        defer { cleanUp() }
        let saved = try store.save(Self.link())
        let attrs = try #require(attributes(account: saved.id))
        #expect(attrs[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        #expect((attrs[kSecAttrSynchronizable as String] as? NSNumber)?.boolValue != true)
    }
}
#endif
