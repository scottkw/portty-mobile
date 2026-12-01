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

struct HostListView: View {
    let directory: HostDirectory
    @State private var showingAdd = false
    @State private var didFirstRefresh = false

    var body: some View {
        NavigationStack {
            List {
                if let banner = directory.credentialBanner {
                    // Plan 02-15 adds Replace Key with the credential form it opens.
                    Section {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(banner.title).font(.headline)
                                Text(banner.body).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(TerminalPresentation.StatusRole.attention.color)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                if directory.refreshFailed {
                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Couldn't reach Tailscale to refresh. Showing your last list.")
                            Button("Refresh Macs") { Task { await directory.refresh() } }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
                ForEach(directory.entries) { entry in
                    HostSectionView(entry: entry, directory: directory)
                }
            }
            .overlay { emptyOrLoading }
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
                #if DIAGNOSTICS
                ToolbarItem(placement: .secondaryAction) {
                    NavigationLink("Diagnostics") { DiagnosticsView() }
                }
                #endif
            }
            .navigationDestination(for: SessionRoute.self) { route in
                TerminalScreen(route: route, directory: directory)
            }
            .sheet(isPresented: $showingAdd) {
                TypedMacForm(directory: directory) { showingAdd = false }
            }
        }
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
    var title: String {
        switch self {
        case .expiring(0): "Tailscale key expires today"
        case .expiring(1): "Tailscale key expires in 1 day"
        case .expiring(let days): "Tailscale key expires in \(days) days"
        case .expired: "Tailscale key expired"
        }
    }

    var body: String {
        switch self {
        case .expiring: "Replace it to keep finding new Macs."
        case .expired: "Your cached and typed Macs still work. Replace the key to find new Macs."
        }
    }
}

/// Plan 02-10 moves this into the Add Macs sheet with the UI-SPEC example-name copy.
struct TypedMacForm: View {
    let directory: HostDirectory
    let done: () -> Void
    @State private var name = ""
    @State private var error: TypedHostError?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Mac name", text: $name)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(add)
                    if let error {
                        Text(Self.message(error)).foregroundStyle(.red)
                    }
                }
                Section {
                    Button("Add Mac", action: add)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("Add Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel", action: done) }
        }
    }

    private func add() {
        do {
            try directory.addTyped(name)
            done()
        } catch {
            self.error = error
        }
    }

    private static func message(_ error: TypedHostError) -> String {
        switch error {
        case .empty: "Enter your Mac's name."
        case .duplicate: "That Mac is already in your list."
        case .invalid: "Enter the full name of your Mac."
        }
    }
}
