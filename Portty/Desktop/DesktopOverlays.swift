import PorttyKit
import SwiftUI

/// What the desktop screen shows for the connection's state, in the UI-SPEC's words. Pure, so every state is testable.
/// The banner views are the terminal's (TerminalOverlays): same glass capsule, same Back online.
struct DesktopPresentation: Equatable {
    typealias StatusRole = TerminalPresentation.StatusRole
    typealias Banner = TerminalPresentation.Banner

    enum Action: Equatable { case tryAgain, backToMacs, openSettings }

    /// Banners under the connection banner, in stacking order (UI-SPEC Banners).
    enum Notice: Hashable {
        case slowConnection
        case someoneUsing
        /// A guest's lease holder (other, owner, physical, unavailable), only while the guest has control.
        case lease(GuestLease)
    }

    /// A final state: replaces the stage, keeps the nav title and back button (UI-SPEC Final states).
    struct FinalContent: Equatable {
        let icon: String
        let role: StatusRole
        let title: String
        let body: String
        let primary: Action
        let secondary: Action?
    }

    /// The lock card at the bottom of the stage (UI-SPEC Lock card): with the Unlock This Mac button when the hello
    /// granted unlock, text only otherwise.
    enum LockCard: Equatable {
        case unlockHere
        case atMac
    }

    /// A card shown instead of a picture (UI-SPEC Stage cards). Mac states have no buttons.
    struct StageCard: Equatable {
        let icon: String
        let role: StatusRole
        let title: String
        let body: String
        var steps: [String] = []
        var actions: [Action] = []
    }

    /// Line 2 of the principal title is "Desktop · {statusWord}".
    let statusWord: String
    let dotRole: StatusRole
    let banner: Banner?
    /// At most two banners show in all, and Reconnecting hides these.
    let notices: [Notice]
    let showsConnectingCard: Bool
    let connectingText: String
    let finalContent: FinalContent?
    let stageCard: StageCard?
    var lockCard: LockCard? = nil
    /// The ActivityBanner slot, last in the top stack (QUICK-04): hidden while reconnecting and when two banners show.
    var showsActivityBanner = false

    static let reconnecting = Banner(
        title: "Reconnecting...", body: "The picture comes back when the Mac answers.", role: .attention)
    static let stillTrying = Banner(
        title: "Still trying.", body: "Check that Tailscale is on and the Mac is awake.", role: .attention)
    static let backOnline = Banner(title: "Back online", body: nil, role: .good)

    /// The toast for input the page dropped (UI-SPEC Toasts), or nil for a reason this build does not know. The page sends
    /// each reason at most once per 10 s (and once more for each new lock), so every event shows its toast.
    /// Laptop mode: a tap on the stage, which only zooms and pans (the page throttles it to once per 10 s).
    static let stageTapToast = "Use the trackpad below to click."

    static func blockedInputToast(_ reason: String) -> (text: String, seconds: Double)? {
        switch reason {
        case "viewOnly": ("View Only. Switch to Control in Desktop Options to click and type.", 1.5)
        case "locked": ("Clicks and typing are off while this Mac is locked. Use Unlock This Mac to enter the password.", 5)
        default: nil
        }
    }

    static func make(
        status: DesktopSessionModel.Status, hasPicture: Bool, stillTrying: Bool, backOnline: Bool, macName: String,
        macState: DesktopMacState? = nil, noPicture: Bool = false, slow: Bool = false, heldAtMac: Bool = false,
        viewOnly: Bool = false, locked: Bool = false, canUnlock: Bool = false, lease: GuestLease? = nil,
        guestEnded: Bool = false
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
            (word, role) = locked ? ("Locked", .attention) : hasPicture ? ("Live", .good) : ("Connecting...", .neutral)
            if backOnline { banner = Self.backOnline }
            // The lock card explains a locked Mac, picture or not.
            card = !hasPicture && !backOnline && !locked
        case .reconnecting:
            (word, role) = ("Reconnecting...", .attention)
            banner = stillTrying ? Self.stillTrying : Self.reconnecting
        case .unreachable:
            // The Can't reach or No picture card replaces the banner.
            (word, role) = ("Can't reach", .attention)
        case .final(let state):
            let content = finalContent(state, macName: macName)
            (word, role, final) = (content.word, content.final.role, content.final)
        }
        if viewOnly, word == "Live" || word == "Locked" { word += " · View Only" }
        // A guest ending covers the stage like a final state: no banner, card, notice or lock card shows over it.
        let over = final != nil || guestEnded
        if guestEnded { (banner, card) = (nil, false) }
        // Can't reach outranks a Mac state from the last connection; a Mac state explains a missing picture better.
        let stage: StageCard? = if over {
            nil
        } else if status == .unreachable, !noPicture {
            cantReach(macName)
        } else {
            macState.flatMap(stageCard) ?? (noPicture ? Self.noPicture(macName) : nil)
        }
        if stage != nil { card = false }
        var notices: [Notice] = []
        if !status.isReconnecting, !over {
            if slow { notices.append(.slowConnection) }
            if heldAtMac { notices.append(.someoneUsing) }
            if let lease, lease.state != .you, lease.state != .free { notices.append(.lease(lease)) }
        }
        // Any other card or a final state outranks the lock card (the Mac viewer's showUnlock); it stays while reconnecting.
        let lock: LockCard? = locked && !over && stage == nil ? (canUnlock ? .unlockHere : .atMac) : nil
        let shown = Array(notices.prefix(banner == nil ? 2 : 1))
        return DesktopPresentation(
            statusWord: word, dotRole: role, banner: banner, notices: shown,
            showsConnectingCard: card, connectingText: "Connecting to \(macName)...", finalContent: final,
            stageCard: stage, lockCard: lock,
            showsActivityBanner: !status.isReconnecting && (banner == nil ? 0 : 1) + shown.count < 2)
    }

    private static func cantReach(_ macName: String) -> StageCard {
        StageCard(
            icon: "wifi.exclamationmark", role: .attention, title: "Can't reach \(macName)",
            body: "Check that it's awake and Tailscale is on. Portty keeps trying.", actions: [.tryAgain])
    }

    /// One combined card: iOS cannot tell a Local Network denial from other media-path failures (D-25).
    private static func noPicture(_ macName: String) -> StageCard {
        StageCard(
            icon: "exclamationmark.triangle.fill", role: .attention, title: "No picture from \(macName)",
            body: "Portty reached the Mac, but the picture can't get through. Check each of these, then try again:",
            steps: [
                "1. Tailscale is connected on this device.",
                "2. Local Network is on for Portty: Settings > Privacy & Security > Local Network.",
                "3. Your tailnet allows UDP port 7444 between this device and the Mac.",
                "4. The Mac's firewall allows Portty.",
            ],
            actions: [.tryAgain, .openSettings])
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
        // The whole name always shows: when it no longer fits the stage (largest text, landscape, keyboard up), the card
        // scrolls instead of truncating (UI-SPEC long-text backstop).
        ViewThatFits(in: .vertical) {
            card
            ScrollView { card }.scrollBounceBehavior(.basedOnSize)
        }
    }

    private var card: some View {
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

/// A card over the black stage (UI-SPEC Stage cards): icon in its role, title, body, then any steps and buttons.
struct DesktopStageCardView: View {
    let card: DesktopPresentation.StageCard
    var perform: (DesktopPresentation.Action) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 12) {
                Image(systemName: card.icon)
                    .font(.system(size: 28))
                    .foregroundStyle(card.role.color)
                    .accessibilityHidden(true)
                Text(card.title).font(.headline)
                Text(card.body).font(.body).foregroundStyle(.secondary)
                if !card.steps.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(card.steps, id: \.self) { Text($0) }
                    }
                    .font(.footnote)
                    .multilineTextAlignment(.leading)
                }
            }
            .accessibilityElement(children: .combine)
            ForEach(Array(card.actions.enumerated()), id: \.offset) { index, action in
                if index == 0 {
                    Button(action.title) { perform(action) }.buttonStyle(.borderedProminent)
                } else {
                    Button(action.title) { perform(action) }.buttonStyle(.bordered)
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: 400)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal, 16)
    }
}

/// The lock card (UI-SPEC Lock card): a glass row at the bottom of the stage. It stacks when the text no longer fits on
/// one line (large Dynamic Type, a narrow iPhone).
struct DesktopLockCard: View {
    let card: DesktopPresentation.LockCard
    /// The text-only variant's words; a guest's says to ask the person at the Mac.
    var atMacText = Self.atMacDefault
    static let atMacDefault = "This Mac is locked. Unlock it at the Mac."
    let unlock: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { content }
            VStack(spacing: 12) { content }
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("desktop.lockCard")
    }

    @ViewBuilder private var content: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.fill").foregroundStyle(DesktopPresentation.StatusRole.attention.color)
                .accessibilityHidden(true)
            switch card {
            case .unlockHere: Text("This Mac is locked").font(.headline)
            case .atMac: Text(atMacText).font(.headline)
            }
        }
        .accessibilityElement(children: .combine)
        if card == .unlockHere {
            Button("Unlock This Mac", action: unlock)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("desktop.unlock")
        }
    }
}

/// Slow connection (dismissable) and Someone is using this Mac (informational), below the connection banner.
struct DesktopNoticeBanner: View {
    let notice: DesktopPresentation.Notice
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            switch notice {
            case .slowConnection:
                content(
                    icon: "tortoise.fill", role: .attention, title: "Slow connection",
                    body: "The picture may freeze. Move closer to Wi-Fi, check the Mac's network, or pause big downloads.")
                Button("Dismiss", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
            case .someoneUsing:
                content(
                    icon: "hand.raised.fill", role: .neutral, title: "Someone is using this Mac",
                    body: "Your clicks and typing wait until they stop.")
            case .lease(let lease):
                leaseContent(lease)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: Capsule())
    }

    /// The guest copy lives in the flagged file (UI-SPEC U-20); without the flag no lease notice is ever made.
    @ViewBuilder private func leaseContent(_ lease: GuestLease) -> some View {
        #if GUEST_LINKS
        if let banner = GuestCopy.leaseBanner(lease) {
            content(icon: banner.icon, role: banner.role, title: banner.title, body: banner.body)
        }
        #endif
    }

    private func content(icon: String, role: DesktopPresentation.StatusRole, title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(role.color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                // Verbatim: a lease holder's name from another guest is never read as markdown or a link (T-05-26).
                Text(verbatim: title).font(.headline)
                Text(body).font(.body).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The zoom HUD (UI-SPEC Toasts): a glass capsule, top centre 8 pt below the nav bar, while the zoom changes.
struct DesktopZoomHUDView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold).monospacedDigit())
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .glassEffect(.regular, in: Capsule())
            .accessibilityLabel(text == "Fit" ? "Zoom, fit to screen" : "Zoom \(text)")
            .accessibilityIdentifier("desktop.zoomHUD")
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
        case .openSettings: "Open Settings"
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
