import PorttyKit

/// One openable sidebar row: a Desktop row or a session.
struct SidebarItem: Equatable {
    let surface: SurfaceRef
    /// The session name, or "Desktop".
    let title: String
    let macName: String

    /// The Go menu title (UI-SPEC Menu bar commands); the system truncates it.
    var goTitle: String { "\(title) on \(macName)" }
}

/// The sidebar's top-to-bottom rows (CONTEXT D-12): Macs in list order, and per Mac the Desktop row first, then its
/// sessions. HostSectionView renders from this, so the Go items (Cmd+1...Cmd+9) can never differ from the sidebar.
enum SidebarOrder {
    static func items(for entry: HostEntry) -> [SidebarItem] {
        let mac = entry.host.displayName
        var items: [SidebarItem] = []
        if entry.showsDesktopRow {
            items.append(SidebarItem(surface: SurfaceRef(host: entry.host, kind: .desktop), title: "Desktop", macName: mac))
        }
        // A checking Mac keeps its last-known sessions; only Ready ones are listed (HostRowContent explains the rest).
        if entry.state == .ready {
            items += entry.sessions.map {
                SidebarItem(surface: SurfaceRef(host: entry.host, kind: .session(id: $0.id)), title: $0.name, macName: mac)
            }
        }
        return items
    }

    static func items(entries: [HostEntry]) -> [SidebarItem] {
        entries.flatMap(items(for:))
    }

    /// Next or Previous Item: wraps at either end; with no current row (or one no longer listed) Next starts at the
    /// first and Previous at the last. Nil only when there are no rows.
    static func neighbour(of current: SurfaceRef?, in items: [SidebarItem], forward: Bool) -> SurfaceRef? {
        guard !items.isEmpty else { return nil }
        guard let index = items.firstIndex(where: { $0.surface == current }) else {
            return (forward ? items.first : items.last)?.surface
        }
        let step = forward ? 1 : items.count - 1
        return items[(index + step) % items.count].surface
    }
}
