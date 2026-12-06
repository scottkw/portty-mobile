#if GUEST_LINKS
import Foundation
import Observation
import PorttyKit

/// App-wide guest links (plan 05-07): saving a link when it is opened (CONTEXT D-18) and the backend a guest desktop
/// runs over. The window's WorkspaceModel owns the desktop itself.
@MainActor @Observable
final class GuestLinks {
    /// A host that fails MacHost validation cannot pass GuestLink.parse, so the live default never throws in practice.
    @ObservationIgnored let makeBackend: (GuestLink) throws -> any MacBackend
    @ObservationIgnored private let store: GuestLinkStore
    /// Saved links, newest opened first (Shared with You, Settings > Guest Links). Only this process writes recents;
    /// plan 05-10 adds the reload on window activation.
    private(set) var recents: [GuestLinkRecord] = []
    /// A stored item no longer decodes: saves fail until Delete All clears it, so Settings keeps that button enabled.
    private(set) var unreadable = false

    init(store: GuestLinkStore = GuestLinkStore(),
         makeBackend: @escaping (GuestLink) throws -> any MacBackend = { LiveMacBackend(host: try MacHost($0.host)) }) {
        self.store = store
        self.makeBackend = makeBackend
        reload()
    }

    /// A failed read keeps the last list: locked is transient, and an empty list would look like every link was lost.
    func reload() {
        do {
            recents = try store.loadAll()
            unreadable = false
        } catch GuestLinkStoreError.unreadable {
            unreadable = true
        } catch {}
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
        defer { reload() }
        try store.deleteAll()
    }
}
#endif
