#if GUEST_LINKS
import PorttyKit
import SwiftUI

/// Open a Guest Link (UI-SPEC U-10, U-11): a link is validated, then confirmed by its Mac and host, and only Connect
/// opens it. The token is never shown, and checked text leaves the field at once (CONTEXT D-11, D-12).
struct GuestPasteSheet: View {
    let guestLinks: GuestLinks
    let workspace: WorkspaceModel
    @State private var typed = ""
    @State private var link: GuestLink?
    @State private var error: String?

    static let wrongShape = "This isn't a Portty Share Desktop link. Ask the person at the Mac to copy it again from Share Desktop."
    static let saveFailed = "Couldn't save this on your device. Try again."

    var body: some View {
        NavigationStack {
            Form {
                if let link { confirmation(link) } else { intake }
                if let error {
                    Section {
                        Label {
                            Text(error)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(TerminalPresentation.StatusRole.attention.color)
                        }
                        .accessibilityIdentifier("guest.error")
                    }
                }
            }
            .navigationTitle("Open a Guest Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { workspace.presentedSheet = nil } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationSizing(.form)
    }

    private var intake: some View {
        Section {
            Text("Paste a Share Desktop link that someone sent you. The person at that Mac chooses whether to let you in.")
            // Vertical, so a long link wraps; Return arrives as a newline and checks.
            TextField("Type the link", text: $typed, axis: .vertical)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .privacySensitive()
                .accessibilityIdentifier("guest.field")
                .onChange(of: typed) { _, text in
                    guard text.contains(where: \.isNewline) else { return }
                    typed = text.filter { !$0.isNewline }
                    check()
                }
            Button("Check Link", action: check)
                .buttonStyle(.bordered)
                .disabled(typed.isEmpty)
        }
    }

    private func confirmation(_ link: GuestLink) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(link.displayName).font(.headline)
                Label("Share Desktop link for \(link.host)", systemImage: "link")
            }
            Button { connect(link) } label: { Text("Connect").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
            Button("Use a Different Link") {
                self.link = nil
                error = nil
            }
            .buttonStyle(.borderless)
        }
    }

    /// Users paste wrapped links: line breaks go before parsing (GuestLink.parse trims the ends itself).
    private func check() {
        guard !typed.isEmpty else { return }
        accept(GuestLink.parse(typed.filter { !$0.isNewline }))
        if link != nil { typed = "" }
    }

    private func accept(_ result: Result<GuestLink, GuestLinkError>) {
        switch result {
        case .success(let valid):
            error = nil
            link = valid
        case .failure:
            error = Self.wrongShape
        }
    }

    private func connect(_ link: GuestLink) {
        do {
            try guestLinks.connect(link, in: workspace)
            workspace.presentedSheet = nil
        } catch {
            self.error = Self.saveFailed
        }
    }
}
#endif
