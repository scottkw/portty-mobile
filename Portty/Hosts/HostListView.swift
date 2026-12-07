import PorttyKit
import SwiftUI

struct SessionRoute: Hashable {
    let host: MacHost
    let sessionID: String
    let sessionName: String

    var macName: String { host.displayName }
}

extension MacHost {
    /// First DNS label, for example `studio`.
    var displayName: String { fqdn.split(separator: ".").first.map(String.init) ?? fqdn }
}

/// The Macs list: the sidebar at regular width (with a selection), the stack root at compact width. Sheets and the
/// first-refresh guard live in the window's WorkspaceModel, so a size-class swap keeps them.
struct HostListView: View {
    let directory: HostDirectory
    /// The window's open surface at regular width; nil in the compact stack.
    let selection: Binding<SurfaceRef?>?
    @Environment(WorkspaceModel.self) private var workspace
    /// Optional so views built without the app's environment (tests) still render.
    @Environment(DemoMode.self) private var demoMode: DemoMode?
    #if GUEST_LINKS
    @Environment(GuestLinks.self) private var guestLinks: GuestLinks?
    #endif

    var body: some View {
        list
            .overlay { if !emptyIsRow && !showsFullChecklist { emptyOrLoading } }
            .animation(.easeInOut(duration: 0.2), value: directory.isSetUp)
            .navigationTitle("Macs")
            .refreshable { await directory.refresh() }
            .task { await workspace.refreshOnce() }
            .toolbar {
                if directory.isDemo {
                    // UI-SPEC U-06: no + and no Settings, so nothing in Demo reaches the Keychain or credential forms.
                    ToolbarItem(placement: .primaryAction) {
                        Button("Exit Demo", systemImage: "rectangle.portrait.and.arrow.right") {
                            withAnimation(.easeInOut(duration: 0.2)) { demoMode?.exit() }
                        }
                    }
                } else {
                    ToolbarItem(placement: .primaryAction) {
                        #if GUEST_LINKS
                        // UI-SPEC U-10: the + becomes a menu only with the guest flag.
                        Menu {
                            Button("Add a Mac", systemImage: "desktopcomputer") { workspace.presentedSheet = .addMacs }
                            Button("Open a Guest Link", systemImage: "link") { workspace.presentedSheet = .guestLink }
                        } label: { Image(systemName: "plus") }
                            .accessibilityLabel("Add")
                            .help("Add")
                        #else
                        Button { workspace.presentedSheet = .addMacs } label: { Image(systemName: "plus") }
                            .accessibilityLabel("Add Mac")
                            .help("Add Mac")
                        #endif
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button { workspace.presentedSheet = .settings } label: { Image(systemName: "gearshape") }
                            .accessibilityLabel("Settings")
                            .help("Settings")
                    }
                }
            }
    }

    @ViewBuilder
    private var list: some View {
        if let selection {
            List(selection: selection) { rows }.listStyle(.sidebar)
        } else {
            List { rows }
        }
    }

    @ViewBuilder
    private var rows: some View {
        #if GUEST_LINKS
        // UI-SPEC: the first section, above credential banners, in Demo Mode too (CONTEXT D-10, D-13).
        if let guestLinks, showsPending {
            PendingGuestLinkSection(guestLinks: guestLinks, isDemo: directory.isDemo)
        }
        #endif
        if directory.isDemo { DemoModeBanner() }
        if let banner = directory.credentialBanner, let kind = directory.credential?.kind {
            let deadEnd = banner.deadEnd(for: kind)
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(deadEnd.title).font(.headline)
                            Text(deadEnd.body).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(TerminalPresentation.StatusRole.attention.color)
                    }
                    .accessibilityElement(children: .combine)
                    Button(SettingsCredentialRow.Action.replace(kind).title) { workspace.presentedSheet = .replace(kind) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        if directory.refreshFailed {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(DeadEnd.refreshFailed.title)
                    Button(DeadEnd.Action.refreshMacs.title) { Task { await directory.refresh() } }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        // No .tag and no NavigationLink(value:): checklist rows are never a sidebar selection.
        if showsFullChecklist {
            SetupChecklistFull(rows: directory.checklistRows, addMac: { workspace.presentedSheet = .addMacs },
                               tryDemo: tryDemo)
            #if GUEST_LINKS
            GuestLinkFooter { workspace.presentedSheet = .guestLink }
            #endif
        } else if !directory.isDemo && !directory.isSetUp && !directory.entries.isEmpty {
            // UI-SPEC: fades out over 200 ms the moment the app is set up; the Mac sections stay in place.
            SetupChecklistCompact(rows: directory.checklistRows, tryDemo: tryDemo)
                .transition(.opacity)
        }
        ForEach(directory.entries) { entry in
            HostSectionView(entry: entry, directory: directory, compact: selection == nil)
        }
        // Below a banner the empty state is a row: as an overlay it drew over the banner and took its taps.
        if emptyIsRow && !showsFullChecklist {
            Section { emptyOrLoading }.listRowBackground(Color.clear)
        }
        #if GUEST_LINKS
        // UI-SPEC: the last section, below every own Mac; hidden when empty and in Demo Mode (CONTEXT D-19, D-10).
        if let guestLinks, showsSharedWithYou {
            SharedWithYouSection(guestLinks: guestLinks)
        }
        #endif
    }

    private var showsSharedWithYou: Bool {
        #if GUEST_LINKS
        !directory.isDemo && !(guestLinks?.recents.isEmpty ?? true)
        #else
        false
        #endif
    }

    private var showsPending: Bool {
        #if GUEST_LINKS
        guestLinks.map { $0.pending != nil || $0.pendingUnreadable } ?? false
        #else
        false
        #endif
    }

    /// With other rows in the list, the empty state is a row too, so it never draws over them.
    private var emptyIsRow: Bool { hasNotice || showsSharedWithYou || showsPending }

    /// CONTEXT D-01: with no Mac in the list, the checklist shows while there is no credential or no Mac has ever
    /// worked; set up with a credential, "No online Macs found" shows instead. Demo Mode never shows it (D-06).
    private var showsFullChecklist: Bool {
        !directory.isDemo && directory.entries.isEmpty && !directory.isLoadingFirstList
            && (directory.credential == nil || !directory.isSetUp)
    }

    private var tryDemo: (() -> Void)? {
        demoMode.map { demoMode in { withAnimation(.easeInOut(duration: 0.2)) { demoMode.enter() } } }
    }

    private var hasNotice: Bool {
        (directory.credentialBanner != nil && directory.credential != nil) || directory.refreshFailed
    }

    @ViewBuilder
    private var emptyOrLoading: some View {
        if directory.entries.isEmpty {
            if directory.isLoadingFirstList {
                ProgressView()
            } else {
                let deadEnd = DeadEnd.noMacFound
                ContentUnavailableView {
                    Label { Text(deadEnd.title).font(.title2.weight(.semibold)) } icon: { Image(systemName: "desktopcomputer") }
                } description: {
                    Text(deadEnd.body)
                } actions: {
                    ForEach(deadEnd.actions, id: \.self) { action in
                        switch action {
                        case .refreshMacs:
                            Button(action.title) { Task { await directory.refresh() } }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.large)
                        case .setupHelp:
                            Button(action.title) { workspace.presentedSheet = .setupHelp }
                                .buttonStyle(.bordered)
                        case .tryDemo:
                            if let tryDemo { Button(action.title, action: tryDemo).buttonStyle(.bordered) }
                        default:
                            EmptyView()
                        }
                    }
                }
            }
        }
    }
}

extension CredentialBanner {
    /// Only an API key has a date, so `.expiring` is key copy; `.expired` on an OAuth client means Tailscale refused it.
    func deadEnd(for kind: TailscaleCredential.Kind) -> DeadEnd {
        switch (self, kind) {
        case (.expiring(let days), _): .keyExpiring(days: days)
        case (.expired, .apiKey): .keyExpired
        case (.expired, .oauthClient): .clientRejected
        }
    }
}
