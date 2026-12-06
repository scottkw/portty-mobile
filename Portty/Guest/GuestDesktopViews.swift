#if GUEST_LINKS
import PorttyKit
import SwiftUI

/// Every guest desktop string (UI-SPEC "Guest desktop", U-20): inside the flag, so a flag-off build carries none.
enum GuestCopy {
    static let waiting = "Waiting for approval"
    static let youreIn = "You're in. You can watch until the person at the Mac allows more."
    static let viewOnlyTap = "View only. Ask the person at the Mac to allow control."
    static let viewOnlyHint = "View only. The person at the Mac can allow control."
    static let lockCard = "This Mac is locked. Ask the person at the Mac to unlock it."
    static let pasteNeedsControl = "Paste to Mac needs control. Ask the person at the Mac to allow it."
    static let removeFailed = "Couldn't remove this from your device. Try again."

    static func waitingTitle(_ mac: String) -> String { "Waiting for approval at \(mac)" }
    static let waitingBody =
        "The person at that Mac sees your name and chooses whether to let you in. Portty waits up to 5 minutes."

    /// Line 2 of the principal title. `word` is the desktop presentation's, " · View Only" already appended.
    static func statusLine(word: String, waiting: Bool, end: GuestEnd?) -> String {
        switch end {
        case .unreachable: "Guest · Can't reach"
        case .some: "Guest · Disconnected"
        case nil: "Guest · \(waiting ? Self.waiting : word)"
        }
    }

    /// One toast per rights message, its changes in the UI-SPEC's order: toasts never stack, so a message that grants
    /// control and clipboard together says both. No rights yet counts as none granted.
    static func rightsToast(from old: DesktopRights?, to new: DesktopRights) -> String? {
        var parts: [String] = []
        if new.control != (old?.control ?? false) {
            parts.append(new.control ? "You can now click and type on this Mac" : "Control was turned off")
        }
        if new.clipboard != (old?.clipboard ?? false) {
            parts.append(new.clipboard ? "You can now copy text to and from this Mac" : "Clipboard was turned off")
        }
        return parts.isEmpty ? nil : parts.joined(separator: ". ")
    }

    struct LeaseBanner: Equatable {
        let icon: String
        let role: DesktopPresentation.StatusRole
        let title: String
        let body: String
    }

    /// Who holds the input lease (UI-SPEC U-18); nil when it is this guest or nobody.
    static func leaseBanner(_ lease: GuestLease) -> LeaseBanner? {
        let wait = "Your clicks and typing wait until they stop."
        switch lease.state {
        case .you, .free: return nil
        case .other: return LeaseBanner(icon: "hand.raised.fill", role: .neutral, title: "\(lease.name) is controlling", body: wait)
        case .owner: return LeaseBanner(icon: "hand.raised.fill", role: .neutral, title: "The person at the Mac is controlling", body: wait)
        case .physical: return LeaseBanner(icon: "hand.raised.fill", role: .neutral, title: "Someone is using this Mac", body: wait)
        case .unavailable:
            return LeaseBanner(
                icon: "exclamationmark.triangle.fill", role: .attention, title: "Control paused",
                body: "Portty on the Mac can't tell if someone is at it, so your clicks and typing are held back.")
        }
    }
}

/// Each guest ending as one final state (UI-SPEC "Guest final states", the DeadEnd shape, CONTEXT D-05): the cause,
/// the next step, and the buttons that apply, primary first. No copy names a code, a token or the protocol.
struct GuestEndCopy: Equatable {
    enum Button: Equatable {
        case close, askAgain, watchHere, tryAgain, reconnect, deleteLink, getTailscale

        var title: String {
            switch self {
            case .close: "Close"
            case .askAgain: "Ask Again"
            case .watchHere: "Watch Here"
            case .tryAgain: "Try Again"
            case .reconnect: "Reconnect"
            case .deleteLink: "Delete Link"
            case .getTailscale: ChecklistRow.Action.getTailscale.title
            }
        }

        /// Starts one new connection through the model's reconnect entry (tryAgain).
        var reconnects: Bool { [.askAgain, .watchHere, .tryAgain, .reconnect].contains(self) }
    }

    let icon: String
    let role: DesktopPresentation.StatusRole
    let title: String
    let body: String
    let buttons: [Button]

    init(_ end: GuestEnd, mac: String) {
        switch end {
        case .denied:
            (icon, role, title, buttons) = ("nosign", .neutral, "\(mac) didn't let you in", [.close])
            body = "The person at that Mac didn't let you in, or removed you earlier. You can't ask again while this share is on."
        case .admitTimeout:
            (icon, role, title, buttons) = ("clock", .neutral, "No answer from \(mac)", [.askAgain, .close])
            body = "Nobody let you in within 5 minutes. Ask again when the person at the Mac is ready."
        case .revoked:
            (icon, role, title, buttons) = ("nosign", .neutral, "You were disconnected", [.close])
            body = "The person at that Mac ended your connection. You can't rejoin while this share is on."
        case .shareEnded:
            (icon, role, title, buttons) = ("stop.circle", .neutral, "Sharing has ended", [.deleteLink, .close])
            body = "\(mac) stopped sharing its desktop, so this link no longer works. Ask the person at that Mac for a new link."
        case .linkInvalid:
            (icon, role, title, buttons) =
                ("exclamationmark.triangle.fill", .attention, "This link no longer works", [.deleteLink, .close])
            body = "The share has ended, or the link is incomplete. Ask the person who shared it for a new link."
        case .deviceNotAllowed:
            (icon, role, title, buttons) = ("exclamationmark.triangle.fill", .attention, "This device can't open this link", [.close])
            body = "Open it on a device you sign in to Tailscale with yourself, on the same tailnet as the Mac that shared it. Tagged devices and devices shared in from another tailnet can't use it."
        case .replaced:
            (icon, role, title, buttons) = ("rectangle.on.rectangle", .neutral, "Opened elsewhere on this device", [.watchHere, .close])
            body = "This link was opened again on this device, in another Portty window or in a browser. Only one can watch at a time."
        case .tooManyViewers:
            (icon, role, title, buttons) = ("person.3.fill", .neutral, "Too many viewers", [.tryAgain, .close])
            body = "\(mac) can't take another viewer right now. Try again in a moment."
        case .lostWhileWaiting:
            (icon, role, title, buttons) = ("wifi.exclamationmark", .neutral, "Connection lost while waiting", [.askAgain, .close])
            body = "Portty lost the connection before \(mac) let you in. Ask again to send a new request to the person at the Mac."
        case .backgrounded:
            (icon, role, title, buttons) =
                ("moon.zzz", .neutral, "Disconnected while Portty was in the background", [.reconnect, .close])
            body = "Guest connections close when Portty leaves the screen. Reconnect to keep watching \(mac). If \(mac) hadn't let you in yet, the person at the Mac is asked again."
        case .unreachable(tailscaleOff: false):
            (icon, role, title, buttons) = ("wifi.exclamationmark", .attention, "Can't reach \(mac)", [.tryAgain, .close])
            body = "Check that the Mac is awake and that this device is on the same tailnet. Guest links work only on the tailnet of the Mac that shared them."
        case .unreachable(tailscaleOff: true):
            (icon, role, title, buttons) = ("network.slash", .attention, "Can't reach \(mac)", [.tryAgain, .getTailscale, .close])
            body = "This device isn't connected to Tailscale. Open the Tailscale app and connect, then try again."
        }
    }

    /// Too many viewers keeps Try Again disabled this long after the close (UI-SPEC U-15).
    static func holdsTryAgain(_ end: GuestEnd) -> Bool { end == .tooManyViewers }
    static let tryAgainHold: Duration = .seconds(2)
}

/// The Waiting card (UI-SPEC "Guest desktop"): the Phase 3 stage card style, with Cancel.
struct GuestWaitingCard: View {
    let mac: String
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 12) {
                Image(systemName: "clock").font(.system(size: 28))
                    .foregroundStyle(DesktopPresentation.StatusRole.neutral.color)
                    .accessibilityHidden(true)
                Text(GuestCopy.waitingTitle(mac)).font(.headline)
                Text(GuestCopy.waitingBody).font(.body).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Button("Cancel", action: cancel).buttonStyle(.bordered)
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: 400)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal, 16)
    }
}

/// A guest ending over the stage (the DesktopFinalView pattern: nav title and back kept, the page underneath).
struct GuestFinalView: View {
    let copy: GuestEndCopy
    let holdTryAgain: Bool
    let perform: (GuestEndCopy.Button) -> Void
    @State private var held = true

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(copy.title).font(.title2.weight(.semibold))
            } icon: {
                Image(systemName: copy.icon).foregroundStyle(copy.role.color)
            }
        } description: {
            Text(copy.body)
        } actions: {
            VStack(spacing: 16) {
                ForEach(Array(copy.buttons.enumerated()), id: \.offset) { index, button in
                    buttonView(button, primary: index == 0)
                }
            }
            .padding(.top, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .task {
            guard holdTryAgain else { return held = false }
            try? await Task.sleep(for: GuestEndCopy.tryAgainHold)
            held = false
        }
    }

    @ViewBuilder private func buttonView(_ button: GuestEndCopy.Button, primary: Bool) -> some View {
        if button == .getTailscale {
            Link(button.title, destination: ChecklistRow.Action.getTailscale.url).buttonStyle(.bordered)
        } else if primary {
            Button(button.title, role: button == .deleteLink ? .destructive : nil) { perform(button) }
                .buttonStyle(.borderedProminent)
                .disabled(button == .tryAgain && holdTryAgain && held)
        } else {
            Button(button.title) { perform(button) }.buttonStyle(.bordered)
        }
    }
}

/// A lease banner under the connection banner; the holder's name is shown verbatim, never as markdown (T-05-26).
struct GuestLeaseBannerView: View {
    let banner: GuestCopy.LeaseBanner

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: banner.icon).foregroundStyle(banner.role.color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: banner.title).font(.headline)
                Text(banner.body).font(.body).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: Capsule())
    }
}
#endif
