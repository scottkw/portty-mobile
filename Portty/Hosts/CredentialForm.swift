import PorttyKit
import SwiftUI

/// What the user typed into the Add Macs sheet, kept for the life of one sheet so switching options loses nothing.
/// Memory only; never persisted.
@MainActor @Observable
final class AddMacsDraft {
    var clientID = ""
    var clientSecret = ""
    var apiKey = ""
    var macName = ""
    /// Only used when Tailscale doesn't report an API key's expiry. Tailscale's own default is 90 days.
    var expiryDays = 90
}

/// Checks a credential with Tailscale through `HostDirectory.connect`, which saves it only after a real device list.
@MainActor @Observable
final class CredentialFormModel {
    let kind: TailscaleCredential.Kind
    let replacing: Bool
    let draft: AddMacsDraft
    private(set) var isBusy = false
    private(set) var errorText: String?
    private(set) var showsDaysField = false
    private(set) var didConnect = false
    @ObservationIgnored private let directory: HostDirectory

    init(directory: HostDirectory, kind: TailscaleCredential.Kind, replacing: Bool, draft: AddMacsDraft) {
        self.directory = directory
        self.kind = kind
        self.replacing = replacing
        self.draft = draft
    }

    var canSubmit: Bool {
        guard !isBusy else { return false }
        return switch kind {
        case .oauthClient: !Self.trim(draft.clientID).isEmpty && !Self.trim(draft.clientSecret).isEmpty
        case .apiKey: !Self.trim(draft.apiKey).isEmpty
        }
    }

    func submit() async {
        guard canSubmit else { return }
        isBusy = true
        errorText = nil
        defer { isBusy = false }
        let credential: TailscaleCredential = switch kind {
        case .oauthClient: .oauthClient(id: Self.trim(draft.clientID), secret: Self.trim(draft.clientSecret))
        case .apiKey: .apiKey(Self.trim(draft.apiKey))
        }
        do {
            try await directory.connect(credential, manualExpiryDays: showsDaysField ? draft.expiryDays : nil)
            didConnect = true
        } catch {
            switch error {
            case .rejected:
                errorText = switch kind {
                case .oauthClient: "Tailscale didn't accept this client. Check the ID and secret, and that it can read devices."
                case .apiKey: "Tailscale didn't accept this key. Check that you copied all of it and that it hasn't expired."
                }
            case .unreachable: errorText = "Couldn't reach Tailscale. Check your connection and try again."
            case .needsExpiryDays: showsDaysField = true
            case .storeFailed: errorText = "Couldn't save this on your device. Try again."
            case .cancelled: break
            }
        }
    }

    private static func trim(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// The OAuth client or API key form, pushed from the Add Macs sheet or presented by Replace Key.
struct CredentialForm: View {
    @State private var model: CredentialFormModel
    /// Bumped by Connect; `.task(id:)` runs the submit and cancels it if the form goes away (nothing is then saved).
    @State private var submitRequest = 0
    let done: () -> Void

    init(directory: HostDirectory, kind: TailscaleCredential.Kind, replacing: Bool, draft: AddMacsDraft,
         done: @escaping () -> Void) {
        _model = State(initialValue: CredentialFormModel(directory: directory, kind: kind, replacing: replacing, draft: draft))
        self.done = done
    }

    var body: some View {
        @Bindable var draft = model.draft
        Form {
            Section {
                switch model.kind {
                case .oauthClient:
                    TextField("Client ID", text: $draft.clientID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Client secret", text: $draft.clientSecret)
                case .apiKey:
                    SecureField("API key", text: $draft.apiKey)
                }
                if let errorText = model.errorText {
                    Text(errorText).foregroundStyle(.red)
                }
            } footer: {
                Text(model.kind == .oauthClient
                    ? "Create an OAuth client in the Tailscale admin console with read access to devices."
                    : "Create a key in the Tailscale admin console. It stops working after the date you chose, up to 90 days.")
            }
            .disabled(model.isBusy)

            if model.showsDaysField {
                Section {
                    Stepper(draft.expiryDays == 1 ? "Expires in 1 day" : "Expires in \(draft.expiryDays) days",
                            value: $draft.expiryDays, in: 1...90)
                } footer: {
                    Text("Tailscale didn't say when this key expires. Enter the number of days you chose when you created it.")
                }
                .disabled(model.isBusy)
            }

            Section {
                Button { submitRequest += 1 } label: {
                    if model.isBusy {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Connecting...")
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        Text("Connect Tailscale").frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!model.canSubmit)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
        .onSubmit { if model.canSubmit { submitRequest += 1 } }
        .task(id: submitRequest) {
            guard submitRequest > 0 else { return }
            await model.submit()
            if model.didConnect { done() }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var title: String {
        switch (model.kind, model.replacing) {
        case (.oauthClient, false): "Tailscale OAuth client"
        case (.apiKey, false): "Tailscale API key"
        case (.oauthClient, true): "Replace Client"
        case (.apiKey, true): "Replace Key"
        }
    }
}
