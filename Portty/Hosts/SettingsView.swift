import PorttyKit
import SwiftUI

/// The Tailscale section's credential row as pure values, so the UI-SPEC copy is unit-tested without a window.
/// Built from CredentialSummary, which never holds the secret.
struct SettingsCredentialRow: Equatable {
    enum Action: Hashable {
        case connect
        case replace(TailscaleCredential.Kind)
        case remove(TailscaleCredential.Kind)

        var title: String {
            switch self {
            case .connect: "Connect Tailscale"
            case .replace(.apiKey): "Replace Key"
            case .replace(.oauthClient): "Replace Client"
            case .remove(.apiKey): "Remove Key"
            case .remove(.oauthClient): "Remove Client"
            }
        }
    }

    struct RemovalPrompt: Equatable {
        let title: String
        let message: String
        let confirm: String
        let keep: String

        init(kind: TailscaleCredential.Kind) {
            switch kind {
            case .apiKey:
                title = "Remove Tailscale key?"
                message = "Portty forgets this key on this device. Macs found through Tailscale leave your list. Macs you typed in stay."
                confirm = "Remove Key"
                keep = "Keep Key"
            case .oauthClient:
                title = "Remove Tailscale client?"
                message = "Portty forgets this client on this device. Macs found through Tailscale leave your list. Macs you typed in stay."
                confirm = "Remove Client"
                keep = "Keep Client"
            }
        }
    }

    let title: String
    let detail: String?
    let role: TerminalPresentation.StatusRole?
    let actions: [Action]

    static func make(summary: CredentialSummary?, banner: CredentialBanner?) -> SettingsCredentialRow {
        guard let summary else {
            return SettingsCredentialRow(title: "Not connected", detail: nil, role: nil, actions: [.connect])
        }
        let actions: [Action] = [.replace(summary.kind), .remove(summary.kind)]
        let title = summary.kind == .apiKey ? "API key" : "OAuth client"
        switch summary.expiry {
        case .expired?:
            return SettingsCredentialRow(title: title, detail: "Expired", role: .attention, actions: actions)
        case _ where banner == .expired:
            // Tailscale refused a credential that hasn't reached its own date (revoked).
            let detail = summary.kind == .apiKey ? "Key expired" : "Client stopped working"
            return SettingsCredentialRow(title: title, detail: detail, role: .attention, actions: actions)
        case nil:
            return SettingsCredentialRow(title: title, detail: summary.clientIDSuffix.map { "Client ID ending \($0)" },
                                         role: nil, actions: actions)
        case .ok(let days)?, .expiringSoon(let days)?:
            let detail = days == 0 ? "Expires today" : days == 1 ? "Expires in 1 day" : "Expires in \(days) days"
            return SettingsCredentialRow(title: title, detail: detail, role: nil, actions: actions)
        }
    }
}

/// Settings sheet: the Tailscale credential, the terminal font size, laptop mode (iPhone Duo only), the app lock, Guest
/// Links (guest builds only), Help, Diagnostics (Diagnostics builds only), licences and the privacy policy.
struct SettingsView: View {
    let directory: HostDirectory
    /// Records what Help asked for; the window runs it once this sheet has gone.
    var after: (WorkspaceModel.AfterSettings) -> Void = { _ in }
    @State private var path = NavigationPath()
    @State private var fontSize = SettingsView.fontSize()
    @State private var removing: TailscaleCredential.Kind?
    @State private var removeFailed = false
    @Environment(\.dismiss) private var dismiss
    /// Optional: previews and hosted tests have no window posture, so they show no iPhone Duo section.
    @Environment(DuoPostureModel.self) private var posture: DuoPostureModel?
    @Environment(LaptopModePreference.self) private var laptopPreference: LaptopModePreference?
    #if GUEST_LINKS
    @Environment(GuestLinks.self) private var guestLinks: GuestLinks?
    @State private var confirmingDeleteAll = false
    @State private var deleteAllFailed = false
    #endif

    /// Guideline 5.1.1(i): the privacy policy is linked in the app (CONTEXT D-08). A Link opens Safari, not a web view.
    static let privacyPolicyURL = URL(string: "https://portty.app/privacy")!
    /// "1.0.0 (29944997)": testers and reviewers can tell which build they have.
    static let versionText: String = {
        let info = Bundle.main.infoDictionary!
        return "\(info["CFBundleShortVersionString"] as! String) (\(info["CFBundleVersion"] as! String))"
    }()

    /// The stored per-device size, or the UI-SPEC default 14 pt when none is stored (sessions then follow the Mac).
    static func fontSize(defaults: UserDefaults = .standard) -> Int {
        TerminalFontSize.deviceSize(defaults: defaults) ?? FitMaths.defaultFontSize
    }

    /// UI-SPEC U-14: after Terminal, only on a Duo; the system Toggle look.
    private var duoSection: some View {
        let preference = laptopPreference ?? .shared
        return Section {
            Toggle("Laptop mode (Experimental)", isOn: Binding(get: { preference.isEnabled }, set: { preference.set($0) }))
                .accessibilityIdentifier("settings.laptopMode.toggle")
                .accessibilityLabel("Laptop mode, Experimental")
                .accessibilityHint("Moves the controls below the fold when your iPhone Duo is partly folded and propped up.")
        } header: {
            Text("iPhone Duo")
        } footer: {
            Text("With your iPhone Duo partly folded and propped up, the session sits above the fold and the controls sit below it.")
        }
    }

    private enum Route: Hashable {
        case replace(TailscaleCredential.Kind)
        case connect
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                tailscaleSection
                Section {
                    Stepper(value: $fontSize, in: TerminalFontSize.range) {
                        LabeledContent("Font size", value: "\(fontSize) pt")
                    }
                } header: {
                    Text("Terminal")
                } footer: {
                    Text("Pinch in a session to change this too.")
                }
                if LaptopMode.isToggleVisible(hingeAvailable: posture?.hingeAvailable ?? false) {
                    duoSection
                }
                securitySection
                // UI-SPEC U-21: Guest Links between the app lock and Help.
                #if GUEST_LINKS
                if let guestLinks { guestLinksSection(guestLinks) }
                #endif
                Section("Help") {
                    NavigationLink("Setup Help") {
                        SetupHelpView(directory: directory, addMac: { leave(.addMacs) }, tryDemo: { leave(.demo) })
                    }
                    Button("Try Demo Mode") { leave(.demo) }
                }
                Section {
                    #if DIAGNOSTICS
                    NavigationLink("Diagnostics") { DiagnosticsView() }
                    #endif
                    NavigationLink("Acknowledgements") { AcknowledgementsView() }
                    Link("Privacy Policy", destination: Self.privacyPolicyURL)
                } footer: {
                    VStack(spacing: 8) {
                        Image("AppIconDisplay").resizable().frame(width: 60, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 13.5, style: .continuous))
                            .accessibilityHidden(true)
                        Text("Portty \(Self.versionText)").accessibilityIdentifier("settings.version")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 24)
                }
            }
            .onChange(of: fontSize) { _, size in TerminalFontSize.setDeviceSize(size) }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }.accessibilityIdentifier("settings.close")
                }
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .replace(let kind):
                    // Replace mode: the stored credential stays until Tailscale accepts the new one.
                    CredentialForm(directory: directory, kind: kind, replacing: true, draft: AddMacsDraft()) { popToRoot() }
                case .connect:
                    AddMacsOptions(directory: directory, done: popToRoot, manageSettings: popToRoot)
                        .navigationTitle("Add Macs")
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationSizing(.form)
    }

    private func leave(_ next: WorkspaceModel.AfterSettings) {
        after(next)
        dismiss()
    }

    /// UI-SPEC Settings > Security: the toggle turns on only after the owner confirms once (CONTEXT D-20).
    private var securitySection: some View {
        let lock = LockCoordinator.shared
        return Section {
            Toggle(lock.availability.toggleTitle, isOn: Binding(
                get: { lock.isEnabled },
                set: { on in Task { await lock.setEnabled(on) } }))
                .disabled(lock.toggleDisabled)
                .accessibilityIdentifier("settings.lock.toggle")
        } header: {
            Text("Security")
        } footer: {
            Text(lock.footer)
        }
    }

    #if GUEST_LINKS
    /// UI-SPEC Settings additions: the count and Delete All behind a confirmation (CONTEXT D-18).
    private func guestLinksSection(_ guestLinks: GuestLinks) -> some View {
        Section {
            LabeledContent("Saved links", value: "\(guestLinks.recents.count)")
                .accessibilityIdentifier("settings.guestCount")
            Button("Delete All Guest Links", role: .destructive) { confirmingDeleteAll = true }
                .disabled(guestLinks.recents.isEmpty && !guestLinks.unreadable && guestLinks.pending == nil
                          && !guestLinks.pendingUnreadable)
            if guestLinks.unreadable {
                Text("A saved guest link can't be read. Delete All Guest Links removes it.")
                    .foregroundStyle(.secondary)
            }
            if deleteAllFailed {
                Text("Couldn't remove this from your device. Try again.").foregroundStyle(.red)
            }
        } header: {
            Text("Guest Links")
        } footer: {
            Text("Links you open are kept on this device only, never in iCloud. Portty keeps the 20 most recent.")
        }
        .confirmationDialog("Delete all guest links?", isPresented: $confirmingDeleteAll, titleVisibility: .visible) {
            Button("Delete All Links", role: .destructive) {
                do {
                    try guestLinks.deleteAll()
                    deleteAllFailed = false
                } catch {
                    deleteAllFailed = true
                }
            }
            Button("Keep Links", role: .cancel) {}
        } message: {
            Text("Portty forgets every Share Desktop link saved on this device. To watch those Macs again, you'll need new links.")
        }
    }
    #endif

    private var tailscaleSection: some View {
        let row = SettingsCredentialRow.make(summary: directory.credential, banner: directory.credentialBanner)
        let prompt = removing.map(SettingsCredentialRow.RemovalPrompt.init(kind:))
        return Section("Tailscale") {
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title).font(.headline)
                if let detail = row.detail {
                    if let role = row.role {
                        Label {
                            Text(detail)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(role.color)
                        }
                        .font(.footnote)
                    } else {
                        Text(detail).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            ForEach(row.actions, id: \.self) { action in
                // Accent only on Connect Tailscale and Replace Key/Client (UI-SPEC accent list).
                switch action {
                case .connect:
                    NavigationLink(value: Route.connect) { Text(action.title).foregroundStyle(.tint) }
                case .replace(let kind):
                    NavigationLink(value: Route.replace(kind)) { Text(action.title).foregroundStyle(.tint) }
                case .remove(let kind):
                    Button(action.title, role: .destructive) { removing = kind }
                }
            }
            if removeFailed {
                Text("Couldn't remove this from your device. Try again.").foregroundStyle(.red)
            }
        }
        .confirmationDialog(prompt?.title ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: prompt) { prompt in
            Button(prompt.confirm, role: .destructive) {
                do {
                    try directory.removeCredential()
                    removeFailed = false
                } catch {
                    removeFailed = true
                }
            }
            Button(prompt.keep, role: .cancel) {}
        } message: { prompt in
            Text(prompt.message)
        }
    }

    private func popToRoot() { path = NavigationPath() }
}
