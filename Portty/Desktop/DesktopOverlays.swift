import PorttyKit
import SwiftUI

/// What the desktop screen shows for the connection's state, in the UI-SPEC's words. Pure, so every state is testable.
/// The banner views are the terminal's (TerminalOverlays): same glass capsule, same Back online.
struct DesktopPresentation: Equatable {
    typealias StatusRole = TerminalPresentation.StatusRole
    typealias Banner = TerminalPresentation.Banner

    /// Line 2 of the principal title is "Desktop · {statusWord}".
    let statusWord: String
    let dotRole: StatusRole
    let banner: Banner?
    let showsConnectingCard: Bool
    let connectingText: String

    static let reconnecting = Banner(
        title: "Reconnecting...", body: "The picture comes back when the Mac answers.", role: .attention)
    static let stillTrying = Banner(
        title: "Still trying.", body: "Check that Tailscale is on and the Mac is awake.", role: .attention)
    static let backOnline = Banner(title: "Back online", body: nil, role: .good)

    static func make(
        status: DesktopSessionModel.Status, hasPicture: Bool, stillTrying: Bool, backOnline: Bool, macName: String
    ) -> DesktopPresentation {
        var word: String
        var role: StatusRole
        var banner: Banner?
        var card = false
        switch status {
        case .connecting:
            (word, role) = ("Connecting...", .neutral)
            card = !hasPicture
        case .live:
            // "Live" only once the page shows a frame: streaming can run a moment ahead of the first decoded frame.
            (word, role) = hasPicture ? ("Live", .good) : ("Connecting...", .neutral)
            if backOnline { banner = Self.backOnline }
            card = !hasPicture && !backOnline
        case .reconnecting:
            (word, role) = ("Reconnecting...", .attention)
            banner = stillTrying ? Self.stillTrying : Self.reconnecting
        case .unreachable:
            // shortcut: plan 03-09 replaces this banner with the Can't reach and No picture cards.
            (word, role) = ("Can't reach", .attention)
            banner = Self.stillTrying
        case .final(let page):
            // shortcut: plan 03-08 replaces the body with the final-state content; until then only the status line says it.
            role = .neutral
            switch page {
            case .otherAccount: word = "Account mismatch"
            case .desktopOff: word = "Desktop off"
            default: word = "Couldn't open"
            }
        }
        return DesktopPresentation(
            statusWord: word, dotRole: role, banner: banner, showsConnectingCard: card,
            connectingText: "Connecting to \(macName)...")
    }
}

/// Stage card shown on first open and after a return from background (UI-SPEC Stage cards: Connecting).
struct ConnectingCard: View {
    let text: String

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(text)
                .font(.headline)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: 400)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }
}

/// The banner slot: Back online or the reconnect banner, over the stage, never dimming it.
struct DesktopBanner: View {
    let banner: DesktopPresentation.Banner

    var body: some View {
        if banner.role == .good {
            BackOnlineBanner()
        } else {
            ReconnectBanner(banner: banner)
        }
    }
}
