#if GUEST_LINKS
import Foundation
import PorttyKit
import Security
import Testing
@testable import Portty

/// Same gate as KeychainCredentialStoreTests: an unsigned build has no entitlements at all; REQUIRE_KEYCHAIN=1 (set by
/// the ad hoc signed runs) makes a refused shared group fail the suite instead of skipping it.
let guestKeychainUsable: Bool = {
    if ProcessInfo.processInfo.environment["REQUIRE_KEYCHAIN"] == "1" { return true }
    return (try? GuestLinkStore.sharedGroup()) != nil
}()

/// Hosted in the app, so this is the real Simulator Keychain with the app's entitlements. Each test uses its own
/// service string and deletes its items, so saved guest links of the app itself are never touched.
@MainActor
@Suite("GuestLinkStoreTests", .enabled(if: guestKeychainUsable, "unsigned build: run with CODE_SIGN_IDENTITY=- to use the Keychain"))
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

    /// 05-REVIEW WR-02: one bad item is skipped and flagged, never deleted, and never blocks the valid links.
    @Test func corruptItemIsSkippedAndFlaggedWithoutBlockingValidLinks() throws {
        defer { cleanUp() }
        let kept = try store.save(Self.link(port: 7444))
        let bad = UUID().uuidString
        let add: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: bad,
            kSecAttrAccessGroup: try GuestLinkStore.sharedGroup(), kSecAttrSynchronizable: false,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, kSecValueData: Data("{\"v\":2}".utf8),
        ]
        #expect(SecItemAdd(add as CFDictionary, nil) == errSecSuccess)
        let loaded = try store.loadRecents()
        #expect(loaded.records == [kept] && loaded.unreadable == 1)

        let links = GuestLinks(store: store, makeBackend: { _ in GuestSessionTests.backend([.waiting]) })
        #expect(links.unreadable && links.recents == [kept])
        // Save, open and delete still work for valid links.
        let workspace = WorkspaceModel(directory: HostDirectory { _ in GuestSessionTests.backend([]) })
        defer { workspace.close() }
        let other = try Self.link(port: 7445)
        try links.connect(other, in: workspace)
        #expect(workspace.guest?.link == other)
        #expect(Set(links.recents.map(\.port)) == [7444, 7445])  // both opened in the same second
        try links.delete(link: kept.link)
        #expect(links.recents.map(\.port) == [7445])
        #expect(links.unreadable)
        #expect(attributes(account: bad) != nil)

        try links.deleteAll()
        #expect(!links.unreadable && links.recents.isEmpty)
        #expect(attributes(account: bad) == nil)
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

    @Test func deleteAllClearsPendingButKeepsCredential() throws {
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
        let links = GuestLinks(store: store)
        #expect(links.pending != nil)
        try links.deleteAll()
        #expect(links.pending == nil && links.recents.isEmpty)
        #expect(try store.loadAll().isEmpty)
        #expect(attributes(account: GuestLinkRecord.pendingAccount) == nil)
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

    // MARK: Pending share-sheet link (plan 05-10)

    @Test func savePendingReplacesAnOlderPendingLink() throws {
        defer { cleanUp() }
        try store.savePending(Self.link(port: 7001, token: "old"), now: Date(timeIntervalSince1970: 1_800_000_000))
        try store.savePending(Self.link(port: 7002, token: "new"), now: Date(timeIntervalSince1970: 1_800_000_100))
        let pending = try #require(try store.loadPending())
        #expect(pending.port == 7002)
        #expect(pending.link.capability.token == "new")
        #expect(pending.id == GuestLinkRecord.pendingAccount)
        #expect(try store.loadAll().isEmpty)
        let attrs = try #require(attributes(account: GuestLinkRecord.pendingAccount))
        #expect(attrs[kSecAttrAccessGroup as String] as? String == (try GuestLinkStore.sharedGroup()))
        #expect(attrs[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    }

    @Test func emptyPendingSlotLoadsNil() throws {
        defer { cleanUp() }
        #expect(try store.loadPending() == nil)
        #expect(try store.promotePending() == nil)
    }

    @Test func promotePendingMovesItIntoRecentsAndClearsTheSlot() throws {
        defer { cleanUp() }
        // A recent for the same Mac takes the pending token: one item per host and port.
        let older = try store.save(Self.link(port: 7444, token: "old"), now: Date(timeIntervalSince1970: 1_800_000_000))
        try store.save(Self.link(port: 7445), now: Date(timeIntervalSince1970: 1_800_000_050))
        try store.savePending(Self.link(port: 7444, token: "shared"))
        let promoted = try #require(try store.promotePending(now: Date(timeIntervalSince1970: 1_800_000_100)))
        #expect(promoted.id == older.id)
        #expect(try store.loadPending() == nil)
        let recents = try store.loadAll()
        #expect(recents.map(\.port) == [7444, 7445])
        #expect(recents.first?.link.capability.token == "shared")
    }

    @Test func pendingNeverCountsAgainstTheRecentsCap() throws {
        defer { cleanUp() }
        try store.savePending(Self.link(port: 7999))
        for port in 7001...7021 { try store.save(Self.link(port: port), now: Date(timeIntervalSince1970: 1_800_000_000 + Double(port))) }
        #expect(try store.loadAll().count == GuestLinkRecord.maxRecents)
        #expect(try store.loadPending()?.port == 7999)
    }

    @Test func unreadablePendingIsKeptUntilDismissed() throws {
        defer { cleanUp() }
        try store.save(Self.link(port: 7444))
        try store.writePending(Data("not a link".utf8))
        #expect(throws: GuestLinkStoreError.unreadablePending) { try store.loadPending() }
        // The recents still read: a bad pending item never hides them.
        #expect(try store.loadAll().count == 1)

        let links = GuestLinks(store: store, makeBackend: { _ in GuestSessionTests.backend([.waiting]) })
        #expect(links.pendingUnreadable)
        #expect(links.pending == nil)
        links.reloadPending()
        links.reloadPending()
        #expect(links.pendingUnreadable)
        #expect(attributes(account: GuestLinkRecord.pendingAccount) != nil)
        // Connect cannot open it and does not delete it.
        let workspace = WorkspaceModel(directory: HostDirectory { _ in GuestSessionTests.backend([]) })
        defer { workspace.close() }
        #expect(throws: GuestLinkStoreError.unreadablePending) { try links.connectPending(in: workspace) }
        #expect(workspace.guest == nil)
        #expect(attributes(account: GuestLinkRecord.pendingAccount) != nil)

        try links.dismissPending()
        #expect(!links.pendingUnreadable)
        #expect(attributes(account: GuestLinkRecord.pendingAccount) == nil)
        #expect(links.recents.count == 1)
    }

    @Test func pendingThatFailsValidationIsUnreadable() throws {
        defer { cleanUp() }
        // Well-formed JSON whose host is not a MagicDNS name: GuestLink.parse refuses it.
        let json = #"{"cap":"t","host":"my-mac","openedAt":"2027-01-15T08:00:00Z","port":7444,"savedAt":"2027-01-15T08:00:00Z","v":1}"#
        try store.writePending(Data(json.utf8))
        #expect(throws: GuestLinkStoreError.unreadablePending) { try store.loadPending() }
        let links = GuestLinks(store: store, makeBackend: { _ in GuestSessionTests.backend([.waiting]) })
        #expect(links.pendingUnreadable && links.pending == nil)
    }

    @Test func dismissingAReadablePendingLinkAddsNoRecent() throws {
        defer { cleanUp() }
        try store.savePending(Self.link(port: 7444))
        let links = GuestLinks(store: store, makeBackend: { _ in GuestSessionTests.backend([.waiting]) })
        #expect(links.pending?.port == 7444)
        try links.dismissPending()
        #expect(links.pending == nil)
        #expect(links.recents.isEmpty)
        #expect(try store.loadPending() == nil)
    }

    @Test func connectPendingOpensTheGuestAndMovesItToRecents() throws {
        defer { cleanUp() }
        let link = try Self.link(port: 7444)
        try store.savePending(link)
        let links = GuestLinks(store: store, makeBackend: { _ in GuestSessionTests.backend([.waiting]) })
        let workspace = WorkspaceModel(directory: HostDirectory { _ in GuestSessionTests.backend([]) })
        defer { workspace.close() }
        // Loading never opened it (CONTEXT D-13).
        #expect(workspace.guest == nil)
        try links.connectPending(in: workspace)
        #expect(workspace.guest?.link == link)
        #expect(links.pending == nil)
        #expect(links.recents.map(\.link) == [link])
        // A second tap on a stale button finds an empty slot and opens nothing new.
        let web = workspace.guest?.web
        try links.connectPending(in: workspace)
        #expect(workspace.guest?.web === web)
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
