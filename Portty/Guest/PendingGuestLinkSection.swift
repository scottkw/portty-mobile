#if GUEST_LINKS
import PorttyKit
import SwiftUI

/// The link the share extension saved (plan 05-17), first in the host list (UI-SPEC "Pending-link section"). Nothing
/// opens until Connect (CONTEXT D-13); Demo Mode shows it without Connect (D-10). An item that no longer reads shows a
/// notice with only Dismiss Link, so it is never opened and never dropped without the user seeing it.
struct PendingGuestLinkSection: View {
    let guestLinks: GuestLinks
    let isDemo: Bool
    @Environment(WorkspaceModel.self) private var workspace

    var body: some View {
        Section {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 8) {
                    if let pending = guestLinks.pending {
                        label(title: "Share Desktop link for \(pending.link.displayName)",
                              detail: isDemo ? "Exit Demo to connect." : "Saved from the share sheet. Connect when you're ready.",
                              icon: "link", role: .neutral)
                        if !isDemo {
                            Button("Connect", action: connect).buttonStyle(.borderedProminent)
                        }
                    } else {
                        label(title: "Couldn't read a shared link",
                              detail: "A link saved from the share sheet couldn't be read. Share it to Portty again.",
                              icon: "exclamationmark.triangle.fill", role: .attention)
                    }
                }
                Spacer(minLength: 0)
                Button(action: dismiss) {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Dismiss Link")
            }
        }
    }

    private func label(title: String, detail: String, icon: String, role: TerminalPresentation.StatusRole) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title).font(.headline)
                Text(detail).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: icon).foregroundStyle(role.color)
        }
        .accessibilityElement(children: .combine)
    }

    private func connect() {
        do {
            try guestLinks.connectPending(in: workspace)
        } catch {
            workspace.showToast("Couldn't save this on your device. Try again.", for: .seconds(4))
        }
    }

    private func dismiss() {
        do {
            try guestLinks.dismissPending()
        } catch {
            workspace.showToast("Couldn't remove this from your device. Try again.", for: .seconds(4))
        }
    }
}
#endif
