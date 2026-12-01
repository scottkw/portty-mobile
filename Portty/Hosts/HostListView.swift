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

    var body: some View {
        NavigationStack {
            List {
                ForEach(directory.entries) { entry in
                    Section {
                        rows(for: entry)
                    } header: {
                        header(for: entry)
                    }
                }
            }
            .navigationTitle("Macs")
            .refreshable { await directory.refresh() }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showingAdd = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Add Mac")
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

    private func header(for entry: HostEntry) -> some View {
        HStack {
            Text(entry.host.displayName)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if case .checking = entry.probe {
                Label {
                    Text("Checking...")
                } icon: {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder
    private func rows(for entry: HostEntry) -> some View {
        switch entry.probe {
        case .checking:
            EmptyView()
        case .answered(let probe) where probe.sessions.isEmpty:
            Text("Portty is running, but nothing is shared from this Mac. Share a session in Portty on the Mac, then pull down to refresh.")
                .foregroundStyle(.secondary)
        case .answered(let probe):
            ForEach(probe.sessions, id: \.id) { session in
                NavigationLink(value: SessionRoute(host: entry.host, sessionID: session.id, sessionName: session.name)) {
                    Text(session.name).lineLimit(1)
                }
            }
        case .failed:
            Text("Can't reach")
                .foregroundStyle(.secondary)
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
