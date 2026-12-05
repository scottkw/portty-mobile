import Foundation

/// Whose desktop a connection shows: one of this account's Macs (a minted capability), or someone else's through
/// their Share Desktop link (the link's own token, never minted), or Demo Mode's sample desktop, which the page draws
/// itself and which never opens signalling or mints anything. Shared by the relay, the model and the page's init.
public enum DesktopMode: Sendable, Equatable {
    case own
    case guest(GuestLink)
    case demo

    /// The init command's `mode` (bridge.ts).
    public var pageName: String {
        switch self {
        case .own: "own"
        case .guest: "guest"
        case .demo: "demo"
        }
    }
}
