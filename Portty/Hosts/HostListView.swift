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

    var body: some View {
        list
            .overlay { if !hasNotice && !showsFullChecklist { emptyOrLoading } }
            .animation(.easeInOut(duration: 0.2), value: directory.isSetUp)
            .navigationTitle("Macs")
            .refreshable { await directory.refresh() }
            .task { await workspace.refreshOnce() }
            .toolbar {
                if directory.isDemo {
                    // UI-SPEC U-06: no + and no Settings, so nothing in Demo reaches the Keychain or credential forms.
                    ToolbarItem(placement: .primaryAction) {
                        Button("Exit Demo") { withAnimation(.easeInOut(duration: 0.2)) { demoMode?.exit() } }
                    }
                } else {
                    ToolbarItem(placement: .primaryAction) {
                        Button { workspace.presentedSheet = .addMacs } label: { Image(systemName: "plus") }
                            .accessibilityLabel("Add Mac")
                            .help("Add Mac")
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
        if directory.isDemo { DemoModeBanner() }
        if let banner = directory.credentialBanner, let kind = directory.credential?.kind {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(banner.title(for: kind)).font(.headline)
                            Text(banner.body(for: kind)).foregroundStyle(.secondary)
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
                    Text("Couldn't reach Tailscale to refresh. Showing your last list.")
                    Button("Refresh Macs") { Task { await directory.refresh() } }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        // No .tag and no NavigationLink(value:): checklist rows are never a sidebar selection.
        if showsFullChecklist {
            SetupChecklistFull(rows: directory.checklistRows, addMac: { workspace.presentedSheet = .addMacs },
                               tryDemo: tryDemo)
        } else if !directory.isDemo && !directory.isSetUp && !directory.entries.isEmpty {
            // UI-SPEC: fades out over 200 ms the moment the app is set up; the Mac sections stay in place.
            SetupChecklistCompact(rows: directory.checklistRows, tryDemo: tryDemo)
                .transition(.opacity)
        }
        ForEach(directory.entries) { entry in
            HostSectionView(entry: entry, directory: directory)
        }
        // Below a banner the empty state is a row: as an overlay it drew over the banner and took its taps.
        if hasNotice && !showsFullChecklist {
            Section { emptyOrLoading }.listRowBackground(Color.clear)
        }
    }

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
                ContentUnavailableView {
                    Label { Text("No online Macs found").font(.title2.weight(.semibold)) } icon: { Image(systemName: "desktopcomputer") }
                } description: {
                    Text("Make sure Portty is running on a Mac signed in to the same Tailscale account, then pull down to refresh.")
                } actions: {
                    Button("Refresh Macs") { Task { await directory.refresh() } }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
            }
        }
    }
}

extension CredentialBanner {
    /// Only an API key has a date, so `.expiring` is key copy; `.expired` on an OAuth client means Tailscale refused it.
    func title(for kind: TailscaleCredential.Kind) -> String {
        switch (self, kind) {
        case (.expiring(0), _): "Tailscale key expires today"
        case (.expiring(1), _): "Tailscale key expires in 1 day"
        case (.expiring(let days), _): "Tailscale key expires in \(days) days"
        case (.expired, .apiKey): "Tailscale key expired"
        case (.expired, .oauthClient): "Tailscale client stopped working"
        }
    }

    func body(for kind: TailscaleCredential.Kind) -> String {
        switch (self, kind) {
        case (.expiring, _): "Replace it to keep finding new Macs."
        case (.expired, .apiKey): "Your cached and typed Macs still work. Replace the key to find new Macs."
        case (.expired, .oauthClient): "Your cached and typed Macs still work. Replace the client to find new Macs."
        }
    }
}
