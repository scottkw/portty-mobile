import PorttyKit
import SwiftUI

/// What the terminal screen shows for a session's state, in the UI-SPEC's words. Pure, so every state is testable.
struct TerminalPresentation: Equatable {
    enum StatusRole: Equatable { case good, attention, neutral }

    struct Banner: Equatable {
        let title: String
        let body: String?
        let role: StatusRole
    }

    enum Action: Equatable { case backToMacs, showLastScreen, reconnectSession }

    struct FinalContent: Equatable {
        let title: String
        let body: String
        let primary: Action
        let secondary: Action?
    }

    let statusWord: String
    let dotRole: StatusRole
    let banner: Banner?
    let showsConnectingOverlay: Bool
    let connectingText: String
    let finalContent: FinalContent?

    static func make(
        status: TerminalSessionModel.Status, hasRendered: Bool, isReadOnly: Bool, bannerVisible: Bool,
        stillTrying: Bool, sessionName: String, backOnline: Bool = false, showsLastScreen: Bool = false
    ) -> TerminalPresentation {
        var word: String
        var role: StatusRole
        var banner: Banner?
        var final: FinalContent?
        switch status {
        case .connecting:
            (word, role) = ("Connecting...", .neutral)
        case .live:
            (word, role) = (isReadOnly ? "Live · Read-only" : "Live", .good)
            if backOnline { banner = Banner(title: "Back online", body: nil, role: .good) }
        case .reconnecting:
            (word, role) = ("Reconnecting...", .attention)
            if stillTrying {
                banner = Banner(title: "Still trying.", body: "Check that Tailscale is on and the Mac is awake.", role: .attention)
            } else if bannerVisible {
                banner = Banner(title: "Reconnecting...", body: "Typing resumes when the session is back.", role: .attention)
            }
        case .final(.shareStopped):
            (word, role) = ("Sharing off", .neutral)
            final = FinalContent(
                title: "Sharing was turned off",
                body: "The Mac stopped sharing this session. Turn sharing back on in Portty on the Mac, then open it again.",
                primary: .backToMacs, secondary: nil)
        case .final(.sessionEnded):
            (word, role) = ("Ended", .neutral)
            if !showsLastScreen {
                final = FinalContent(
                    title: "Session ended", body: "This session was closed on the Mac.",
                    primary: .backToMacs, secondary: .showLastScreen)
            }
        case .final(.otherAccount):
            (word, role) = ("Account mismatch", .attention)
            final = FinalContent(
                title: "Different Tailscale account",
                body: "This Mac only accepts devices signed in to the same Tailscale account. Sign in to the same account in the Tailscale app, then reconnect.",
                primary: .reconnectSession, secondary: .backToMacs)
        }
        return TerminalPresentation(
            statusWord: word, dotRole: role, banner: banner,
            showsConnectingOverlay: status == .connecting && !hasRendered,
            connectingText: "Connecting to \(sessionName)...", finalContent: final)
    }
}

extension TerminalPresentation.StatusRole {
    /// Status colours go on the dot or icon only; words stay label or secondaryLabel.
    var color: Color {
        switch self {
        case .good: Color(uiColor: .systemGreen)
        case .attention: Color(uiColor: .systemOrange)
        case .neutral: Color(uiColor: .secondaryLabel)
        }
    }
}

extension TerminalPresentation.Action {
    var title: String {
        switch self {
        case .backToMacs: "Back to Macs"
        case .showLastScreen: "Show Last Screen"
        case .reconnectSession: "Reconnect Session"
        }
    }
}

struct StatusDot: View {
    let role: TerminalPresentation.StatusRole

    var body: some View {
        Circle().fill(role.color).frame(width: 8, height: 8).accessibilityHidden(true)
    }
}

/// Glass capsule over the terminal, which stays fully visible and undimmed.
struct ReconnectBanner: View {
    let banner: TerminalPresentation.Banner

    var body: some View {
        VStack(spacing: 4) {
            Text(banner.title).font(.headline)
            if let body = banner.body { Text(body).font(.body).foregroundStyle(.secondary) }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// Shown for 1.5 s after a reconnect that showed the banner; the screen removes it.
struct BackOnlineBanner: View {
    var body: some View {
        Label {
            Text("Back online").font(.headline)
        } icon: {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(TerminalPresentation.StatusRole.good.color)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: Capsule())
    }
}

/// A 1.5 s confirmation such as "Copied".
struct TerminalToast: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .multilineTextAlignment(.center)
            // Wraps to its full height even where little height is left (largest text, landscape, keyboard up).
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            // A capsule while it is one line (the radius clamps to half the height); wrapped lines keep their corners.
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// Sharing off, session ended or account mismatch: replaces the terminal body. No automatic retry.
struct FinalStateView: View {
    let content: TerminalPresentation.FinalContent
    let perform: (TerminalPresentation.Action) -> Void

    var body: some View {
        ContentUnavailableView {
            Text(content.title).font(.title2.weight(.semibold))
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
        .background(Color(uiColor: .systemBackground))
    }
}
