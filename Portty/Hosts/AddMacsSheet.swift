import PorttyKit
import SwiftUI

/// The "+" sheet: an OAuth client, an API key, or a typed Mac name (which needs no credential).
struct AddMacsSheet: View {
    /// The UI-SPEC example name; not a real Mac. The boundary gate exempts exactly this literal.
    static let exampleName = "my-mac.tailnet.ts.net"

    enum Option: Hashable {
        case oauthClient, apiKey, typedName
        /// Replaces the two credential rows: one credential per device.
        case connected

        var title: String {
            switch self {
            case .oauthClient: "Tailscale OAuth client"
            case .apiKey: "Tailscale API key"
            case .typedName: "Type a Mac name"
            case .connected: "Tailscale connected"
            }
        }

        var subtitle: String {
            switch self {
            case .oauthClient: "Recommended. Finds your online Macs automatically and doesn't expire."
            case .apiKey: "Finds your Macs automatically. Expires after at most 90 days."
            case .typedName: "Works with no Tailscale key. Use a name like \(AddMacsSheet.exampleName)."
            case .connected: "Manage in Settings"
            }
        }
    }

    static func options(hasCredential: Bool) -> [Option] {
        hasCredential ? [.connected, .typedName] : [.oauthClient, .apiKey, .typedName]
    }

    let directory: HostDirectory
    /// Called by "Manage in Settings" just before the sheet dismisses itself; the host list then presents Settings.
    let manageSettings: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AddMacsOptions(directory: directory, done: { dismiss() }, manageSettings: { manageSettings(); dismiss() })
                .navigationTitle("Add Macs")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { dismiss() }.accessibilityIdentifier("addMacs.close")
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationSizing(.form)
    }
}

/// The Add Macs option list and its forms; used inside the sheet and pushed from Settings' Connect Tailscale.
/// Needs an enclosing NavigationStack.
struct AddMacsOptions: View {
    let directory: HostDirectory
    let done: () -> Void
    let manageSettings: () -> Void
    /// Typed values for the life of this list, so switching options loses nothing.
    @State private var draft = AddMacsDraft()

    var body: some View {
        List {
            Section {
                ForEach(AddMacsSheet.options(hasCredential: directory.credential != nil), id: \.self) { option in
                    if option == .connected {
                        Button(action: manageSettings) { row(option) }
                            .foregroundStyle(.primary)
                    } else {
                        NavigationLink(value: option) { row(option) }
                    }
                }
            } footer: {
                Text("No admin access in Tailscale? Type a Mac name instead. It needs no key.")
            }
        }
        .navigationDestination(for: AddMacsSheet.Option.self) { option in
            switch option {
            case .oauthClient, .apiKey:
                CredentialForm(directory: directory, kind: option == .oauthClient ? .oauthClient : .apiKey,
                               replacing: false, draft: draft, done: done)
            case .typedName, .connected:
                TypedMacForm(directory: directory, draft: draft, done: done)
            }
        }
    }

    private func row(_ option: AddMacsSheet.Option) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(option.title)
            Text(option.subtitle).font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct TypedMacForm: View {
    let directory: HostDirectory
    @Bindable var draft: AddMacsDraft
    let done: () -> Void
    @State private var error: TypedHostError?

    var body: some View {
        Form {
            Section {
                TextField("Mac name", text: $draft.macName, prompt: Text(AddMacsSheet.exampleName))
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(add)
                if let error {
                    Text(Self.message(error)).foregroundStyle(.red)
                }
            }
            Section {
                Button(action: add) { Text("Add Mac").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(draft.macName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Type a Mac name")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func add() {
        do {
            try directory.addTyped(draft.macName)
            done()
        } catch {
            self.error = error
        }
    }

    static func message(_ error: TypedHostError) -> String {
        switch error {
        case .empty: "Enter your Mac's name."
        case .invalid: "Use the full name, like \(AddMacsSheet.exampleName)."
        case .duplicate: "That Mac is already in your list."
        }
    }
}
