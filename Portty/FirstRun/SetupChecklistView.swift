import PorttyKit
import SwiftUI

/// One checklist row as pure values (UI-SPEC checklist table), so the copy is unit-tested without a window.
struct ChecklistRow: Equatable, Identifiable {
    enum Kind: Equatable { case done, needsAttention, notCheckedYet, checking }

    enum Action: Equatable {
        case getTailscale, getPortty

        var title: String {
            switch self {
            case .getTailscale: "Get Tailscale"
            case .getPortty: "Get Portty for Mac"
            }
        }

        var url: URL {
            switch self {
            case .getTailscale: URL(string: "https://apps.apple.com/app/id1470499037")!
            case .getPortty: URL(string: "https://portty.app")!
            }
        }

        var hint: String {
            switch self {
            case .getTailscale: "Opens the App Store"
            case .getPortty: "Opens portty.app in Safari"
            }
        }
    }

    static let titles = [
        "Tailscale is connected on this device",
        "Same Tailscale account as your Mac",
        "Portty 2.0 or later on your Mac",
        "Something shared from your Mac",
    ]
    static let footer = "Steps 2 to 4 are checked when Portty reaches one of your Macs."

    let step: Int
    let kind: Kind
    let statusLine: String
    let action: Action?

    var id: Int { step }
    var title: String { Self.titles[step - 1] }

    var statusWord: String {
        switch kind {
        case .done: "Done"
        case .needsAttention: "Needs attention"
        case .notCheckedYet: "Not checked yet"
        case .checking: "Checking"
        }
    }

    var accessibilityLabel: String { "Step \(step) of 4, \(title), \(statusWord). \(statusLine)" }

    static func make(_ statuses: [ChecklistItemStatus]) -> [ChecklistRow] {
        statuses.enumerated().map { index, status in row(step: index + 1, status: status) }
    }

    private static func row(step: Int, status: ChecklistItemStatus) -> ChecklistRow {
        let notDoneAction: Action? = switch step {
        case 1: .getTailscale
        case 3: .getPortty
        default: nil
        }
        switch status {
        case .done(let mac, let sessions):
            return ChecklistRow(step: step, kind: .done, statusLine: doneLine(step: step, mac: mac ?? "Your Mac", sessions: sessions),
                                action: nil)
        case .needsAttention(let mac):
            return ChecklistRow(step: step, kind: .needsAttention, statusLine: attentionLine(step: step, mac: mac ?? "Your Mac"),
                                action: notDoneAction)
        case .notCheckedYet:
            return ChecklistRow(step: step, kind: .notCheckedYet, statusLine: "Checked when Portty reaches a Mac.", action: notDoneAction)
        case .checking:
            return ChecklistRow(step: step, kind: .checking, statusLine: "Checking...", action: notDoneAction)
        }
    }

    private static func doneLine(step: Int, mac: String, sessions: Int?) -> String {
        switch step {
        case 1: return "Connected to your tailnet."
        case 2: return "\(mac) uses the same account."
        case 3: return "\(mac) is running Portty."
        default:
            guard let sessions else { return "\(mac) has Always-available desktop on." }
            return sessions == 1 ? "\(mac) shares 1 session." : "\(mac) shares \(sessions) sessions."
        }
    }

    private static func attentionLine(step: Int, mac: String) -> String {
        switch step {
        case 1: "Install the Tailscale app, sign in with the same account as your Mac, and turn it on."
        case 2: "\(mac) uses a different Tailscale account. Sign this device in to the Mac's account in the Tailscale app."
        case 3: "\(mac) didn't answer like a Mac running Portty. Install or update Portty on the Mac."
        default: "Nothing is shared yet. In Portty on the Mac, share a session or turn on Always-available desktop, then pull down to refresh."
        }
    }
}

extension HostDirectory {
    var checklistRows: [ChecklistRow] {
        ChecklistRow.make(ChecklistStatus.rows(tailscaleUp: tailscaleUp, answers: answers))
    }
}

/// The full checklist (UI-SPEC U-01): list sections, not an overlay, so it scrolls at large text. The host list shows
/// it when there are no Macs and the app is not set up; Settings > Setup Help shows it always.
struct SetupChecklistFull: View {
    let rows: [ChecklistRow]
    let addMac: () -> Void
    /// nil where Demo Mode is unavailable (views built without the app's environment).
    let tryDemo: (() -> Void)?
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        Section {
            header
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
                .padding(.vertical, sizeClass == .regular ? 32 : 16)
                .listRowBackground(Color.clear)
        }
        Section {
            ForEach(rows) { SetupChecklistRowView(row: $0) }
        } header: {
            Text("Checklist")
        } footer: {
            Text(ChecklistRow.footer)
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Set up Portty")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Portty opens the terminal sessions and desktop of your Mac over Tailscale. Work through these steps, or try the demo first.")
                .multilineTextAlignment(.center)
            VStack(spacing: 8) {
                Button(action: addMac) { Text("Add a Mac").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                if let tryDemo {
                    // CONTEXT D-07, UI-SPEC U-03: above the rows, visible without scrolling.
                    Button(action: tryDemo) { Text("Try Demo Mode").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered)
                }
            }
            .controlSize(.large)
            .frame(maxWidth: 320)
            .padding(.top, 16)
        }
    }
}

#if GUEST_LINKS
/// UI-SPEC "Footer link (only with GUEST_LINKS)": below the full checklist in the host list, opening the guest sheet.
struct GuestLinkFooter: View {
    let open: () -> Void

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("Got a Share Desktop link from someone?").foregroundStyle(.secondary)
                Button("Open a Guest Link", action: open).buttonStyle(.borderless)
            }
        }
        .listRowBackground(Color.clear)
    }
}
#endif

/// The compact form: the host list's first section when Macs exist but the app is not set up yet.
struct SetupChecklistCompact: View {
    let rows: [ChecklistRow]
    let tryDemo: (() -> Void)?

    var body: some View {
        Section {
            ForEach(rows) { SetupChecklistRowView(row: $0) }
        } header: {
            Text("Finish setting up")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text(ChecklistRow.footer)
                if let tryDemo {
                    Button("Try Demo Mode", action: tryDemo).buttonStyle(.bordered)
                }
            }
        }
    }
}

/// Settings > Help > Setup Help: the header block and the four rows, live from the same directory.
struct SetupHelpView: View {
    let directory: HostDirectory
    let addMac: () -> Void
    let tryDemo: (() -> Void)?

    var body: some View {
        List { SetupChecklistFull(rows: directory.checklistRows, addMac: addMac, tryDemo: tryDemo) }
            .refreshable { await directory.refresh() }
            .navigationTitle("Setup Help")
            .navigationBarTitleDisplayMode(.inline)
    }
}

struct SetupChecklistRowView: View {
    let row: ChecklistRow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 16) {
                icon.frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.title)
                    Text(row.statusLine)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.accessibilityLabel)
            .accessibilityIdentifier("checklist.step\(row.step)")
            if let action = row.action {
                Link(destination: action.url) { Label(action.title, systemImage: "arrow.up.forward.app") }
                    .buttonStyle(.bordered)
                    .accessibilityHint(action.hint)
                    .padding(.leading, 44)
            }
        }
    }

    @ViewBuilder
    private var icon: some View {
        Group {
            switch row.kind {
            case .done:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(TerminalPresentation.StatusRole.good.color)
            case .needsAttention:
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(TerminalPresentation.StatusRole.attention.color)
            case .notCheckedYet:
                Image(systemName: "circle.dashed").foregroundStyle(TerminalPresentation.StatusRole.neutral.color)
            case .checking:
                ProgressView().controlSize(.small)
            }
        }
        .font(.title3)
        .id(row.kind)
        // UI-SPEC Motion: status icon changes crossfade over 200 ms (opacity only, so Reduce Motion needs nothing more).
        .transition(.opacity)
        .animation(.easeInOut(duration: 0.2), value: row.kind)
    }
}
