#if GUEST_LINKS
import Foundation
import Observation
import os
import PorttyKit

/// App-wide guest links (plan 05-07): saving a link when it is opened (CONTEXT D-18) and the backend a guest desktop
/// runs over. The window's WorkspaceModel owns the desktop itself.
@MainActor @Observable
final class GuestLinks {
    /// A host that fails MacHost validation cannot pass GuestLink.parse, so the live default never throws in practice.
    @ObservationIgnored let makeBackend: (GuestLink) throws -> any MacBackend
    @ObservationIgnored private let store: GuestLinkStore
    private static let log = Logger(subsystem: "app.portty.mobile", category: "guest-links")
    /// Saved links, newest opened first (Shared with You, Settings > Guest Links).
    private(set) var recents: [GuestLinkRecord] = []
    /// A stored item no longer decodes. The valid links still work; Settings says so and keeps Delete All enabled.
    private(set) var unreadable = false
    /// The link the share extension saved and the user has not connected yet (plan 05-10). Never opened without a tap.
    private(set) var pending: GuestLinkRecord?
    /// The pending item no longer reads: the host list shows a notice until Dismiss Link or a newer share replaces it.
    private(set) var pendingUnreadable = false

    init(store: GuestLinkStore = GuestLinkStore(),
         makeBackend: @escaping (GuestLink) throws -> any MacBackend = { LiveMacBackend(host: try MacHost($0.host)) }) {
        self.store = store
        self.makeBackend = makeBackend
        reloadPending()
    }

    /// A failed read keeps the last list: locked is transient, and an empty list would look like every link was lost.
    /// Assigns only on change: every window's activation calls it.
    func reload() {
        do {
            let (loaded, bad) = try store.loadRecents()
            if recents != loaded { recents = loaded }
            if unreadable != (bad > 0) { unreadable = bad > 0 }
        } catch GuestLinkStoreError.unreadable {
            if !unreadable { unreadable = true }
        } catch {}
    }

    /// Re-reads recents and the one pending item; idempotent, so several windows can call it on activation. It never
    /// connects and never deletes (CONTEXT D-13). A failed read other than unreadable keeps what is shown.
    func reloadPending() {
        reload()
        do {
            let loaded = try store.loadPending()
            if pending != loaded { pending = loaded }
            if pendingUnreadable { pendingUnreadable = false }
        } catch GuestLinkStoreError.unreadablePending {
            if pending != nil { pending = nil }
            if !pendingUnreadable {
                pendingUnreadable = true
                Self.log.error("pending guest link unreadable")
            }
        } catch {}
    }

    /// The user's Connect on the pending section: moves the link into recents, then opens it in this window.
    func connectPending(in workspace: WorkspaceModel) throws {
        defer { reloadPending() }
        guard let record = try store.promotePending() else { return }
        try workspace.openGuest(record.link, backend: makeBackend(record.link))
    }

    /// Dismiss Link: deletes the pending item, readable or not, without adding a recent.
    func dismissPending() throws {
        defer { reloadPending() }
        try store.deletePending()
    }

    /// Saves first; only a saved link opens, so a store failure leaves nothing running. Saving a saved link (a Shared
    /// with You row) moves its opened date to now.
    func connect(_ link: GuestLink, in workspace: WorkspaceModel) throws {
        try store.save(link)
        reload()
        try workspace.openGuest(link, backend: makeBackend(link))
    }

    /// Removes the saved item for this link's Mac host and port (plan 05-09's Delete Link).
    func delete(link: GuestLink) throws {
        guard let record = try store.loadAll().first(where: { $0.host == link.host && $0.port == link.port }) else { return }
        try delete(id: record.id)
    }

    func delete(id: String) throws {
        defer { reload() }
        try store.delete(id: id)
    }

    func deleteAll() throws {
        defer { reloadPending() }
        try store.deleteAll()
    }
}
#endif
