#if GUEST_LINKS
import Foundation
import PorttyKit
import Security
import Synchronization

enum GuestLinkStoreError: Error, Equatable {
    /// The device is locked: transient (RESEARCH Pitfall 9).
    case locked
    case failure(OSStatus)
    /// A stored item that does not decode or no longer validates.
    case unreadable
    /// The pending share-sheet item does not decode or no longer validates: shown, never opened, never dropped silently.
    case unreadablePending
}

/// Saved guest links, one Keychain generic password per Mac host and port: this device only, after first unlock,
/// never synchronized, always in the explicit shared access group so the share extension can reach them and the
/// Tailscale credential (default group) stays out of its reach (CONTEXT D-13, D-18; RESEARCH Pitfall 1).
/// The layout is GuestLinkRecord's. Nothing in this file logs a value, and every failure throws to the caller.
final class GuestLinkStore: @unchecked Sendable {
    private let service: String

    init(service: String = GuestLinkRecord.service) {
        self.service = service
    }

    /// One item per host and port: a new link for the same Mac replaces the old token (a new share invalidates the
    /// old link, UI-SPEC U-13) and keeps the first saved date. Saving an existing link is also how it is marked opened.
    /// Past `GuestLinkRecord.maxRecents` the least recently opened go (CONTEXT D-18).
    @discardableResult
    func save(_ link: GuestLink, now: Date = Date()) throws -> GuestLinkRecord {
        if let existing = try loadAll().first(where: { $0.host == link.host && $0.port == link.port }) {
            let record = GuestLinkRecord(id: existing.id, link: link, savedAt: existing.savedAt, openedAt: now)
            var match = try baseQuery()
            match[kSecAttrAccount] = record.id
            let status = SecItemUpdate(match as CFDictionary, [kSecValueData: try record.encoded()] as CFDictionary)
            guard status == errSecSuccess else { throw Self.error(status) }
            return record
        }
        let record = GuestLinkRecord(id: UUID().uuidString, link: link, savedAt: now, openedAt: now)
        var add = try baseQuery()
        add[kSecAttrAccount] = record.id
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecValueData] = try record.encoded()
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw Self.error(status) }
        for old in try loadAll().dropFirst(GuestLinkRecord.maxRecents) { try delete(id: old.id) }
        return record
    }

    /// Recents, newest opened first. The pending share-sheet item is not a recent.
    func loadAll() throws -> [GuestLinkRecord] { try loadRecents().records }

    /// Recents plus how many items no longer decode. A bad item is skipped, never deleted here: it must not block
    /// saving, opening or deleting the valid links (05-REVIEW WR-02), and GuestLinks.unreadable shows it until Delete All.
    func loadRecents() throws -> (records: [GuestLinkRecord], unreadable: Int) {
        var query = try baseQuery()
        query[kSecMatchLimit] = kSecMatchLimitAll
        query[kSecReturnAttributes] = true
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return ([], 0) }
        guard status == errSecSuccess else { throw Self.error(status) }
        guard let items = result as? [[String: Any]] else { throw GuestLinkStoreError.unreadable }
        var unreadable = 0
        let records = try items.compactMap { item -> GuestLinkRecord? in
            guard let account = item[kSecAttrAccount as String] as? String else { throw GuestLinkStoreError.unreadable }
            if account == GuestLinkRecord.pendingAccount { return nil }
            guard let data = item[kSecValueData as String] as? Data,
                  let record = try? GuestLinkRecord.decode(data, id: account)
            else {
                unreadable += 1
                return nil
            }
            return record
        }
        return (records.sorted { $0.openedAt > $1.openedAt }, unreadable)
    }

    func delete(id: String) throws {
        var query = try baseQuery()
        query[kSecAttrAccount] = id
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status) }
    }

    /// Every guest item, read by account only so an unreadable item goes too. That includes the pending share-sheet
    /// item: Settings promises to forget every link on this device, and it holds a token too (05-REVIEW WR-01).
    func deleteAll() throws {
        var query = try baseQuery()
        query[kSecMatchLimit] = kSecMatchLimitAll
        query[kSecReturnAttributes] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return }
        guard status == errSecSuccess else { throw Self.error(status) }
        guard let items = result as? [[String: Any]] else { throw GuestLinkStoreError.unreadable }
        let accounts = items.compactMap { $0[kSecAttrAccount as String] as? String }
        for account in accounts { try delete(id: account) }
    }

    // MARK: Pending share-sheet link (plans 05-17, 05-10)

    /// nil only when there is no pending item. Whatever another process wrote is re-validated by the decode.
    func loadPending() throws -> GuestLinkRecord? {
        var query = try baseQuery()
        query[kSecAttrAccount] = GuestLinkRecord.pendingAccount
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Self.error(status) }
        guard let data = result as? Data,
              let record = try? GuestLinkRecord.decode(data, id: GuestLinkRecord.pendingAccount)
        else { throw GuestLinkStoreError.unreadablePending }
        return record
    }

    /// Writes or replaces the single pending item, the layout the share extension's PendingLinkWriter writes.
    func savePending(_ link: GuestLink, now: Date = Date()) throws {
        try writePending(GuestLinkRecord(id: GuestLinkRecord.pendingAccount, link: link, savedAt: now, openedAt: now).encoded())
    }

    /// Raw bytes under the pending account: savePending, and tests planting an unreadable item.
    func writePending(_ data: Data) throws {
        try deletePending()
        var add = try baseQuery()
        add[kSecAttrAccount] = GuestLinkRecord.pendingAccount
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecValueData] = data
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw Self.error(status) }
    }

    func deletePending() throws {
        try delete(id: GuestLinkRecord.pendingAccount)
    }

    /// Moves the pending link into recents (host:port de-duplication, 20-item cap), then clears the slot. nil when the
    /// slot is empty; an unreadable item throws and stays.
    @discardableResult
    func promotePending(now: Date = Date()) throws -> GuestLinkRecord? {
        guard let pending = try loadPending() else { return nil }
        let record = try save(pending.link, now: now)
        try deletePending()
        return record
    }

    // MARK: Helpers

    private func baseQuery() throws -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccessGroup: try Self.sharedGroup(),
         kSecAttrSynchronizable: false]
    }

    private static func error(_ status: OSStatus) -> GuestLinkStoreError {
        status == errSecInteractionNotAllowed ? .locked : .failure(status)
    }

    private static let cachedGroup = Mutex<String?>(nil)

    /// `<team prefix>.app.portty.mobile.shared`. The prefix is read once from the app's default access group (a
    /// throwaway item saved with no group lands there), so no team ID is written in source. Only success is cached.
    static func sharedGroup() throws -> String {
        if let group = cachedGroup.withLock({ $0 }) { return group }
        let probe: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "app.portty.mobile.groupprobe",
            kSecAttrAccount: UUID().uuidString, kSecAttrSynchronizable: false,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var add = probe
        add[kSecReturnAttributes] = true
        var result: CFTypeRef?
        let status = SecItemAdd(add as CFDictionary, &result)
        guard status == errSecSuccess else { throw error(status) }
        SecItemDelete(probe as CFDictionary)  // a leftover probe holds no data; the group is what matters
        guard let defaultGroup = (result as? [String: Any])?[kSecAttrAccessGroup as String] as? String,
              let dot = defaultGroup.firstIndex(of: "."), dot != defaultGroup.startIndex
        else { throw GuestLinkStoreError.failure(errSecMissingEntitlement) }
        let group = "\(defaultGroup[..<dot]).\(GuestLinkRecord.groupSuffix)"
        cachedGroup.withLock { $0 = group }
        return group
    }
}
#endif
