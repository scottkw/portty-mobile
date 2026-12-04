import Foundation

/// The iPhone's last surface and the recently opened surfaces (CONTEXT D-18, D-19, O-2). Stored in UserDefaults:
/// only SurfaceRefs, so never a capability, token or URL.
public struct SurfaceHistory: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let maxRecents = 8

    public private(set) var v = SurfaceHistory.currentVersion
    /// The surface open when the app was left; nil after Back to Macs, so the next launch shows the list (O-2).
    public private(set) var lastSurface: SurfaceRef?
    /// Newest first, unique, at most `maxRecents`.
    public private(set) var recents: [SurfaceRef] = []

    public init() {}

    public mutating func opened(_ ref: SurfaceRef) {
        lastSurface = ref
        recents.removeAll { $0 == ref }
        recents.insert(ref, at: 0)
        recents = Array(recents.prefix(Self.maxRecents))
    }

    /// Back to Macs clears only the last surface; the recents stay for quick actions.
    public mutating func returnedToList() {
        lastSurface = nil
    }

    /// Stored data is untrusted: an unknown version or anything unreadable is an empty history.
    public static func decode(_ data: Data?) -> SurfaceHistory {
        guard let data, let history = try? JSONDecoder().decode(SurfaceHistory.self, from: data),
              history.v == currentVersion else { return SurfaceHistory() }
        return history
    }

    public func encoded() -> Data {
        // SurfaceRefs and an Int: encoding cannot fail.
        try! JSONEncoder().encode(self)
    }
}

/// One Mac of the cached host list as the quick-action builder sees it.
public struct QuickActionHost: Equatable, Sendable {
    public let host: MacHost
    public let displayName: String
    public let sessions: [CachedSession]
    public let desktopCapable: Bool

    public init(host: MacHost, displayName: String, sessions: [CachedSession], desktopCapable: Bool) {
        self.host = host
        self.displayName = displayName
        self.sessions = sessions
        self.desktopCapable = desktopCapable
    }
}

public struct QuickActionItem: Equatable, Sendable {
    public let title: String
    public let subtitle: String
    public let symbolName: String
    public let surface: SurfaceRef

    public init(title: String, subtitle: String, symbolName: String, surface: SurfaceRef) {
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.surface = surface
    }
}

/// Home Screen quick actions (CONTEXT D-19, UI-SPEC Quick actions): recent surfaces newest first, then the Desktop
/// of the other desktop-capable Macs in list order, duplicates removed, at most `limit`. Titles come only from the
/// cached host list, so a surface the list no longer shows is skipped.
public enum ShortcutItemBuilder {
    public static func items(history: SurfaceHistory, hosts: [QuickActionHost], limit: Int = 4) -> [QuickActionItem] {
        let candidates = history.recents + hosts.filter(\.desktopCapable).map { SurfaceRef(host: $0.host, kind: .desktop) }
        var items: [QuickActionItem] = []
        for ref in candidates where items.count < limit && !items.contains(where: { $0.surface == ref }) {
            guard let host = hosts.first(where: { $0.host == ref.host }) else { continue }
            switch ref.kind {
            case .session(let id):
                guard let session = host.sessions.first(where: { $0.id == id }) else { continue }
                items.append(QuickActionItem(title: session.name, subtitle: host.displayName, symbolName: "terminal", surface: ref))
            case .desktop:
                guard host.desktopCapable else { continue }
                items.append(QuickActionItem(title: "Desktop", subtitle: host.displayName, symbolName: "display", surface: ref))
            }
        }
        return items
    }
}
