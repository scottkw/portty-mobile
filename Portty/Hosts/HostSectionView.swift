import PorttyKit
import SwiftUI
import UIKit

/// The status words, symbol, explanation and action for one Mac, with the UI-SPEC Host states copy verbatim.
struct HostRowContent: Equatable {
    var statusLabel: String
    var symbol: String
    var role: TerminalPresentation.StatusRole
    /// The one non-tappable row shown instead of sessions; nil for Ready.
    var explanation: String?
    var action: DeadEnd.Action?
    var desktopFooter: String?

    static func make(entry: HostEntry) -> HostRowContent {
        var row: HostRowContent
        switch entry.state {
        case nil:
            row = HostRowContent(statusLabel: "Checking...", symbol: "ellipsis", role: .neutral, explanation: nil, action: nil, desktopFooter: nil)
        case .ready:
            row = HostRowContent(
                statusLabel: "Ready", symbol: "checkmark.circle.fill", role: .good, explanation: nil, action: nil,
                desktopFooter: entry.desktopAlways
                    ? nil : "Desktop is off. Turn on Always-available desktop in Portty on the Mac to open its screen.")
        case .nothingShared where entry.showsDesktopRow:
            row = HostRowContent(
                statusLabel: "No shared sessions", symbol: "tray", role: .neutral,
                explanation: "No sessions are shared from this Mac. Share a session in Portty on the Mac, then pull down to refresh.",
                action: nil, desktopFooter: nil)
        case .nothingShared where HostStateMapper.isHedged(.nothingShared, seenPortty: entry.seenPortty):
            row = HostRowContent(.nothingSharedHedged, symbol: "tray", role: .neutral)
        case .nothingShared:
            row = HostRowContent(.nothingShared, symbol: "tray", role: .neutral)
        case .notRunningPortty:
            row = HostRowContent(.notRunningPortty, symbol: "questionmark.app", role: .neutral)
        case .otherAccount:
            row = HostRowContent(.otherAccount, symbol: "person.crop.circle.badge.exclamationmark", role: .attention)
        case .tailscaleOff:
            row = HostRowContent(.tailscaleOff, symbol: "network.slash", role: .attention)
        case .unreachable:
            row = HostRowContent(.macAsleep, symbol: "wifi.exclamationmark", role: .attention)
        }
        // While probing, the last known rows stay under a "Checking..." header.
        if entry.isChecking {
            row.statusLabel = "Checking..."
            row.role = .neutral
            row.action = nil
        }
        return row
    }
}

extension HostRowContent {
    /// A dead-end row: the status label, explanation and action come from the one table (CONTEXT D-04).
    init(_ deadEnd: DeadEnd, symbol: String, role: TerminalPresentation.StatusRole) {
        self.init(statusLabel: deadEnd.title, symbol: symbol, role: role, explanation: deadEnd.body,
                  action: deadEnd.actions.first, desktopFooter: nil)
    }
}

extension HostEntry {
    /// Only a fresh probe counts: while checking, the cached state must not offer the desktop (CONTEXT D-10).
    var showsDesktopRow: Bool {
        DesktopRowRule.isVisible(resolvedState: isChecking ? nil : state, desktopAlways: desktopAlways)
    }
}

/// One Mac: header with its name and status, then its sessions (Ready) or one explanation row.
struct HostSectionView: View {
    let entry: HostEntry
    let directory: HostDirectory
    /// The compact stack's path holds CompactRoute values; the sidebar's selection holds SurfaceRef values.
    let compact: Bool
    @Environment(TerminalSessionStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize

    private var nameLines: Int { typeSize.isAccessibilitySize ? 3 : 1 }

    var body: some View {
        let row = HostRowContent.make(entry: entry)
        Section {
            // The same rows, in the same order, as the Go menu items (SidebarOrder).
            ForEach(SidebarOrder.items(for: entry), id: \.surface) { item in
                if case .session(let id) = item.surface.kind { sessionRow(item, id: id) } else { desktopRow(item) }
            }
            if entry.state != .ready, let explanation = row.explanation {
                VStack(alignment: .leading, spacing: 8) {
                    Text(explanation)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if row.action == .checkMacAgain {
                        Button(DeadEnd.Action.checkMacAgain.title) {
                            Task { await directory.checkAgain(entry.id) }
                        }
                        .buttonStyle(.borderedProminent)
                    } else if let link = row.action?.link {
                        // Opens outside the app and changes nothing; the row updates on the next probe (UI-SPEC).
                        Link(destination: link.url) { Label(link.title, systemImage: "arrow.up.forward.app") }
                            .buttonStyle(.bordered)
                            .accessibilityHint(link.hint)
                    }
                }
                .frame(minHeight: 44)
                .removable(entry, from: directory)
            }
        } header: {
            header(row)
        } footer: {
            if let footer = row.desktopFooter {
                Text(footer)
            }
        }
    }

    /// A row's link: a value of the wrong type pushes nothing (no destination matches it).
    @ViewBuilder
    private func link<Content: View>(_ ref: SurfaceRef, @ViewBuilder label: () -> Content) -> some View {
        if compact {
            NavigationLink(value: WorkspaceModel.CompactRoute.surface(ref), label: label)
        } else {
            NavigationLink(value: ref, label: label)
        }
    }

    private func desktopRow(_ item: SidebarItem) -> some View {
        link(item.surface) {
            Label {
                Text("Desktop")
            } icon: {
                Image(systemName: "display").foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Desktop, \(entry.host.displayName)")
        .accessibilityAddTraits(.isButton)
        .removable(entry, from: directory)
        .modifier(OpensInNewWindow(surface: item.surface))
    }

    private func sessionRow(_ item: SidebarItem, id: String) -> some View {
        let readOnly = store.isKnownReadOnly(fqdn: entry.id, sessionID: id)
        let ref = item.surface
        return link(ref) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .lineLimit(nameLines)
                    .truncationMode(.tail)
                if readOnly {
                    Label("Read-only", systemImage: "lock.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 44)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(readOnly ? "\(item.title), \(entry.host.displayName), read-only" : "\(item.title), \(entry.host.displayName)")
        .accessibilityAddTraits(.isButton)
        .removable(entry, from: directory)
        .modifier(OpensInNewWindow(surface: ref))
    }

    private func header(_ row: HostRowContent) -> some View {
        // UI-SPEC: accessibility sizes reflow to a vertical stack; side by side the status word broke mid-word.
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        return layout {
            Text(entry.host.displayName)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(nameLines)
                .truncationMode(.middle)
                .accessibilityLabel(entry.id)
            if !stacked { Spacer() }
            Label {
                Text(row.statusLabel).foregroundStyle(.secondary)
            } icon: {
                if entry.isChecking {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: row.symbol).foregroundStyle(row.role.color)
                }
            }
            .font(.footnote)
        }
        .textCase(nil)
        .contextMenu {
            Button("Copy Name", systemImage: "doc.on.doc") { UIPasteboard.general.string = entry.id }
        }
    }
}

/// iPad only (CONTEXT D-04): Open in New Window from the context menu or VoiceOver, or drag the row out to make a
/// window. iPhone gets nothing.
private struct OpensInNewWindow: ViewModifier {
    let surface: SurfaceRef
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    @Environment(\.openWindow) private var openWindow
    @Environment(WorkspaceModel.self) private var workspace

    func body(content: Content) -> some View {
        // Demo windows are never restored, so a demo surface never gets a window of its own.
        if supportsMultipleWindows && !workspace.directory.isDemo {
            let opener = WindowOpener(openWindow: openWindow, workspace: workspace)
            content
                .contextMenu {
                    Button("Open in New Window", systemImage: "macwindow.badge.plus") { opener.open(surface) }
                }
                .accessibilityAction(named: "Open in New Window") { opener.open(surface) }
                .onDrag { WindowOpener.itemProvider(for: surface) }
        } else {
            content
        }
    }
}

private extension View {
    /// Typed Macs only; no dialog (cheap to undo by typing the name again).
    @ViewBuilder
    func removable(_ entry: HostEntry, from directory: HostDirectory) -> some View {
        if entry.source == .typed {
            swipeActions {
                Button("Remove Mac", role: .destructive) { directory.removeTyped(entry.id) }
            }
        } else {
            self
        }
    }
}
