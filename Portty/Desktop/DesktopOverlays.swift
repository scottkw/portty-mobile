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

    /// A Mac state shown instead of a picture (UI-SPEC Stage cards); no buttons.
    struct StageCard: Equatable {
        let icon: String
        let role: StatusRole
        let title: String
        let body: String
    }

    /// Line 2 of the principal title is "Desktop · {statusWord}".
    let statusWord: String
    let dotRole: StatusRole
    let banner: Banner?
    let showsConnectingCard: Bool
    let connectingText: String
    let finalContent: FinalContent?
    let stageCard: StageCard?

    static let reconnecting = Banner(
        title: "Reconnecting...", body: "The picture comes back when the Mac answers.", role: .attention)
    static let stillTrying = Banner(
        title: "Still trying.", body: "Check that Tailscale is on and the Mac is awake.", role: .attention)
    static let backOnline = Banner(title: "Back online", body: nil, role: .good)

    static func make(
        status: DesktopSessionModel.Status, hasPicture: Bool, stillTrying: Bool, backOnline: Bool, macName: String,
        macState: DesktopMacState? = nil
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
        case .final(let state):
            let content = finalContent(state, macName: macName)
            (word, role, final) = (content.word, content.final.role, content.final)
        }
        let stage = final == nil ? macState.flatMap(stageCard) : nil
        if stage != nil { card = false }
        return DesktopPresentation(
            statusWord: word, dotRole: role, banner: banner, showsConnectingCard: card,
            connectingText: "Connecting to \(macName)...", finalContent: final, stageCard: stage)
    }

    private static func finalContent(_ state: DesktopFinalState, macName: String) -> (word: String, final: FinalContent) {
        switch state {
        case .desktopOff:
            ("Desktop off", FinalContent(
                icon: "display", role: .neutral, title: "Desktop turned off on \(macName)",
                body: "Turn on Always-available desktop in Portty on the Mac, under Settings, then Sharing, then open it again.",
                primary: .backToMacs, secondary: nil))
        case .tooManyViewers:
            ("Too many viewers", FinalContent(
                icon: "person.3.fill", role: .neutral, title: "Too many viewers",
                body: "\(macName)'s desktop already has as many viewers as it allows. Close it on another device, then try again.",
                primary: .tryAgain, secondary: .backToMacs))
        case .otherAccount:
            ("Account mismatch", FinalContent(
                icon: "person.crop.circle.badge.exclamationmark", role: .attention, title: "Different Tailscale account",
                body: "This Mac only accepts devices signed in to the same Tailscale account. Sign in to the same account in the Tailscale app, then try again.",
                primary: .tryAgain, secondary: .backToMacs))
        case .refused:
            ("Couldn't open", FinalContent(
                icon: "exclamationmark.triangle.fill", role: .attention, title: "Couldn't open this desktop",
                body: "The Mac didn't accept this device. Try again. If it keeps happening, quit and reopen Portty on the Mac.",
                primary: .tryAgain, secondary: .backToMacs))
        }
    }

    /// Locked is the lock card's (plan 03-10); the rest show the picture or nothing to say.
    private static func stageCard(_ state: DesktopMacState) -> StageCard? {
        switch state {
        case .needsPermission:
            StageCard(
                icon: "exclamationmark.triangle.fill", role: .attention, title: "Needs permission on the Mac",
                body: "Portty on the Mac can't show its screen yet. On the Mac, open Portty, go to Settings, then Sharing, and choose Set Up Permissions.")
        case .awaitingApproval:
            StageCard(
                icon: "clock", role: .neutral, title: "Waiting for approval at the Mac",
                body: "macOS is asking someone at the Mac to approve screen access. The picture comes back once it's approved.")
        case .displayAsleep:
            StageCard(
                icon: "moon.fill", role: .neutral, title: "Display asleep",
                body: "The Mac's display is off. The picture comes back when it wakes.")
        case .capturePaused:
            StageCard(
                icon: "pause.circle.fill", role: .attention, title: "Desktop paused",
                body: "Portty stopped showing this Mac's screen after repeated errors. On the Mac, open Portty, go to Settings, then Sharing, and run Test Capture.")
        case .off, .locked, .idle, .streaming, .unknown:
            nil
        }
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

/// A Mac state over the black stage (UI-SPEC Stage cards): icon in its role, title, body.
struct DesktopStageCardView: View {
    let card: DesktopPresentation.StageCard

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: card.icon)
                .font(.system(size: 28))
                .foregroundStyle(card.role.color)
                .accessibilityHidden(true)
            Text(card.title).font(.headline)
            Text(card.body).font(.body).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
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
