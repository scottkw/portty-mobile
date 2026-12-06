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

    init(store: GuestLinkStore = GuestLinkStore(),
         makeBackend: @escaping (GuestLink) throws -> any MacBackend = { LiveMacBackend(host: try MacHost($0.host)) }) {
        self.store = store
        self.makeBackend = makeBackend
    }

    /// Saves first; only a saved link opens, so a store failure leaves nothing running.
    func connect(_ link: GuestLink, in workspace: WorkspaceModel) throws {
        try store.save(link)
        try workspace.openGuest(link, backend: makeBackend(link))
    }

    /// Removes the saved item for this link's Mac host and port (plan 05-09's Delete Link).
    func delete(link: GuestLink) throws {
        guard let record = try store.loadAll().first(where: { $0.host == link.host && $0.port == link.port }) else { return }
        try store.delete(id: record.id)
    }
}
#endif
