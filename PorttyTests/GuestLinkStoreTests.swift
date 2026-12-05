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
}
#endif
