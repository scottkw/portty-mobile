import PorttyKit
import SwiftUI

/// What the desktop screen shows for the connection's state, in the UI-SPEC's words. Pure, so every state is testable.
/// The banner views are the terminal's (TerminalOverlays): same glass capsule, same Back online.
struct DesktopPresentation: Equatable {
    typealias StatusRole = TerminalPresentation.StatusRole
    typealias Banner = TerminalPresentation.Banner

    enum Action: Equatable { case tryAgain, backToMacs }

    /// A final state: replaces the stage, keeps the nav title and back button (UI-SPEC Final states).
    struct FinalContent: Equatable {
        let icon: String
        let role: StatusRole
        let title: String
        let body: String
        let primary: Action
        let secondary: Action?
    }

    /// Line 2 of the principal title is "Desktop · {statusWord}".
    let statusWord: String
    let dotRole: StatusRole
    let banner: Banner?
    let showsConnectingCard: Bool
    let connectingText: String
    let finalContent: FinalContent?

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
        var final: FinalContent?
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
            // shortcut: desktop off and account mismatch show only the status word until 03-08 Task 2 adds their content.
            role = .neutral
            switch page {
            case .otherAccount: word = "Account mismatch"
            case .desktopOff: word = "Desktop off"
            default:
                (word, role) = ("Couldn't open", .attention)
                final = FinalContent(
                    icon: "exclamationmark.triangle.fill", role: .attention, title: "Couldn't open this desktop",
                    body: "The Mac didn't accept this device. Try again. If it keeps happening, quit and reopen Portty on the Mac.",
                    primary: .tryAgain, secondary: .backToMacs)
            }
        }
        return DesktopPresentation(
            statusWord: word, dotRole: role, banner: banner, showsConnectingCard: card,
            connectingText: "Connecting to \(macName)...", finalContent: final)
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

extension DesktopPresentation.Action {
    var title: String {
        switch self {
        case .tryAgain: "Try Again"
        case .backToMacs: "Back to Macs"
        }
    }
}

/// Replaces the stage on a final state; no automatic retry. Same layout as the terminal's FinalStateView, plus the icon.
struct DesktopFinalView: View {
    let content: DesktopPresentation.FinalContent
    let perform: (DesktopPresentation.Action) -> Void

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(content.title).font(.title2.weight(.semibold))
            } icon: {
                Image(systemName: content.icon).foregroundStyle(content.role.color)
            }
        } description: {
            Text(content.body)
        } actions: {
            VStack(spacing: 16) {
                Button(content.primary.title) { perform(content.primary) }
                    .buttonStyle(.borderedProminent)
                if let secondary = content.secondary {
                    Button(secondary.title) { perform(secondary) }
                }
            }
            .padding(.top, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }
}
