import Foundation
import PorttyKit
import Security

/// Saves the single pending guest link the app picks up when it next becomes active (plan 05-10). The item is
/// GuestLinkRecord's: its service, pending account and JSON, in the explicit shared group, this device only, never
/// synchronized (CONTEXT D-13). A newer share replaces an older pending link. Nothing here logs a value.
enum PendingLinkWriter {
    struct Failure: Error, Equatable {
        let status: OSStatus
    }

    static func save(_ link: GuestLink, now: Date = Date()) throws {
        let record = GuestLinkRecord(id: GuestLinkRecord.pendingAccount, link: link, savedAt: now, openedAt: now)
        let item: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: GuestLinkRecord.service,
            kSecAttrAccount: GuestLinkRecord.pendingAccount, kSecAttrAccessGroup: try sharedGroup(),
            kSecAttrSynchronizable: false,
        ]
        // Delete then add, so the item always carries this accessibility whatever an older write left.
        let deleted = SecItemDelete(item as CFDictionary)
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else { throw Failure(status: deleted) }
        var add = item
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecValueData] = try record.encoded()
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    /// `<team prefix>.app.portty.mobile.shared`, derived exactly as GuestLinkStore.sharedGroup() does: a throwaway item
    /// saved with no group lands in the default group (here the shared group, the extension's only one), and its prefix
    /// is read back, so no team ID is written in source. No cache: the extension saves once per run.
    private static func sharedGroup() throws -> String {
        let probe: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "app.portty.mobile.groupprobe",
            kSecAttrAccount: UUID().uuidString, kSecAttrSynchronizable: false,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var add = probe
        add[kSecReturnAttributes] = true
        var result: CFTypeRef?
        let status = SecItemAdd(add as CFDictionary, &result)
        guard status == errSecSuccess else { throw Failure(status: status) }
        SecItemDelete(probe as CFDictionary)  // a leftover probe holds no data; the group is what matters
        guard let defaultGroup = (result as? [String: Any])?[kSecAttrAccessGroup as String] as? String,
              let dot = defaultGroup.firstIndex(of: "."), dot != defaultGroup.startIndex
        else { throw Failure(status: errSecMissingEntitlement) }
        return "\(defaultGroup[..<dot]).\(GuestLinkRecord.groupSuffix)"
    }
}
