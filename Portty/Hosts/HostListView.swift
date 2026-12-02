import PorttyKit
import SwiftUI

struct SessionRoute: Hashable {
    let host: MacHost
    let sessionID: String
    let sessionName: String

    var macName: String { host.displayName }
}

struct DesktopRoute: Hashable {
    let host: MacHost
}

extension MacHost {
    /// First DNS label, for example `studio`.
    var displayName: String { fqdn.split(separator: ".").first.map(String.init) ?? fqdn }
}

struct HostListView: View {
    let directory: HostDirectory
    @State private var showingAdd = false
    @State private var showingSettings = false
    @State private var settingsAfterAdd = false
    @State private var replacingKind: TailscaleCredential.Kind?
    @State private var didFirstRefresh = false

    var body: some View {
        NavigationStack {
            List {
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
                            Button(SettingsCredentialRow.Action.replace(kind).title) { replacingKind = kind }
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
                ForEach(directory.entries) { entry in
                    HostSectionView(entry: entry, directory: directory)
                }
                // Below a banner the empty state is a row: as an overlay it drew over the banner and took its taps.
                if hasNotice {
                    Section { emptyOrLoading }.listRowBackground(Color.clear)
                }
            }
            .overlay { if !hasNotice { emptyOrLoading } }
            .navigationTitle("Macs")
            .refreshable { await directory.refresh() }
            .task {
                guard !didFirstRefresh else { return }
                didFirstRefresh = true
                await directory.refresh()
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showingAdd = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Add Mac")
                        .help("Add Mac")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { showingSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                        .help("Settings")
                }
            }
            .navigationDestination(for: SessionRoute.self) { route in
                TerminalScreen(route: route, directory: directory)
            }
            .navigationDestination(for: DesktopRoute.self) { route in
                DesktopScreen(host: route.host, directory: directory)
            }
            // One sheet at a time: "Manage in Settings" opens Settings once the Add Macs sheet has gone.
            .sheet(isPresented: $showingAdd, onDismiss: {
                if settingsAfterAdd {
                    settingsAfterAdd = false
                    showingSettings = true
                }
            }) {
                AddMacsSheet(directory: directory) { settingsAfterAdd = true }
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView(directory: directory)
            }
            .sheet(isPresented: Binding(get: { replacingKind != nil }, set: { if !$0 { replacingKind = nil } })) {
                if let kind = replacingKind {
                    // Replace mode: the stored credential stays until Tailscale accepts the new one.
                    NavigationStack {
                        CredentialForm(directory: directory, kind: kind, replacing: true, draft: AddMacsDraft()) {
                            replacingKind = nil
                        }
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { replacingKind = nil } }
                        }
                    }
                    .presentationDetents([.medium, .large])
                    .presentationSizing(.form)
                }
            }
        }
    }

    private var hasNotice: Bool {
        (directory.credentialBanner != nil && directory.credential != nil) || directory.refreshFailed
    }

    @ViewBuilder
    private var emptyOrLoading: some View {
        if directory.entries.isEmpty {
            if directory.isLoadingFirstList {
                ProgressView()
            } else if directory.credential == nil {
                ContentUnavailableView {
                    Label { Text("No Macs yet").font(.title2.weight(.semibold)) } icon: { Image(systemName: "desktopcomputer") }
                } description: {
                    Text("Connect Tailscale to find your Macs automatically, or type a Mac's name.")
                } actions: {
                    Button("Add a Mac") { showingAdd = true }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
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
