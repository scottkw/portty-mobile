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
