import Foundation
import PorttyKit
import Testing
@testable import Portty

@MainActor
@Suite("SettingsTests")
struct SettingsTests {
    static func apiKey(_ expiry: KeyExpiry.Status) -> CredentialSummary {
        CredentialSummary(kind: .apiKey, clientIDSuffix: nil, expiry: expiry)
    }

    static let oauth = CredentialSummary(kind: .oauthClient, clientIDSuffix: "abcd", expiry: nil)

    // MARK: Credential row

    @Test func oauthClientShowsTheIDSuffixAndClientActions() {
        let row = SettingsCredentialRow.make(summary: Self.oauth, banner: nil)
        #expect(row.title == "OAuth client")
        #expect(row.detail == "Client ID ending abcd")
        #expect(row.role == nil)
        #expect(row.actions == [.replace(.oauthClient), .remove(.oauthClient)])
        #expect(row.actions.map(\.title) == ["Replace Client", "Remove Client"])
    }

    @Test(arguments: [
        (KeyExpiry.Status.ok(30), "Expires in 30 days"),
        (.expiringSoon(5), "Expires in 5 days"),
        (.expiringSoon(1), "Expires in 1 day"),
        (.expiringSoon(0), "Expires today"),
    ])
    func apiKeyShowsDaysLeft(expiry: KeyExpiry.Status, detail: String) {
        let banner: CredentialBanner? = if case .expiringSoon(let days) = expiry { .expiring(days) } else { nil }
        let row = SettingsCredentialRow.make(summary: Self.apiKey(expiry), banner: banner)
        #expect(row.title == "API key")
        #expect(row.detail == detail)
        #expect(row.role == nil)
        #expect(row.actions == [.replace(.apiKey), .remove(.apiKey)])
        #expect(row.actions.map(\.title) == ["Replace Key", "Remove Key"])
    }

    @Test func expiredApiKeyShowsExpiredInTheAttentionRole() {
        let row = SettingsCredentialRow.make(summary: Self.apiKey(.expired), banner: .expired)
        #expect(row.detail == "Expired")
        #expect(row.role == .attention)
        #expect(row.actions == [.replace(.apiKey), .remove(.apiKey)])
    }

    @Test func revokedCredentialShowsCopyForItsKindWithTheStoredKindsReplace() {
        let key = SettingsCredentialRow.make(summary: Self.apiKey(.ok(40)), banner: .expired)
        #expect(key.detail == "Key expired")
        #expect(key.role == .attention)
        #expect(key.actions.first == .replace(.apiKey))

        let client = SettingsCredentialRow.make(summary: Self.oauth, banner: .expired)
        #expect(client.title == "OAuth client")
        #expect(client.detail == "Client stopped working")
        #expect(client.role == .attention)
        #expect(client.actions.first == .replace(.oauthClient))
    }

    @Test func noCredentialShowsNotConnectedWithConnectTailscale() {
        let row = SettingsCredentialRow.make(summary: nil, banner: nil)
        #expect(row.title == "Not connected")
        #expect(row.detail == nil)
        #expect(row.actions == [.connect])
        #expect(row.actions.map(\.title) == ["Connect Tailscale"])
    }

    @Test func removalPromptsUseTheSpecCopy() {
        let key = SettingsCredentialRow.RemovalPrompt(kind: .apiKey)
        #expect(key.title == "Remove Tailscale key?")
        #expect(key.message
            == "Portty forgets this key on this device. Macs found through Tailscale leave your list. Macs you typed in stay.")
        #expect(key.confirm == "Remove Key")
        #expect(key.keep == "Keep Key")

        let client = SettingsCredentialRow.RemovalPrompt(kind: .oauthClient)
        #expect(client.title == "Remove Tailscale client?")
        #expect(client.message
            == "Portty forgets this client on this device. Macs found through Tailscale leave your list. Macs you typed in stay.")
        #expect(client.confirm == "Remove Client")
        #expect(client.keep == "Keep Client")
    }

    // MARK: Removal

    @Test func confirmingRemovalEmptiesTheStoreAndKeepsTypedMacs() async throws {
        let store = InMemoryCredentialStore()
        let directory = HostDirectoryTests.make(FakeMacs(), store: store,
                                                tailscale: FakeTailscale(.success([HostDirectoryTests.device("studio.example.invalid")])))
        try directory.addTyped("typed.example.invalid")
        try await directory.connect(HostDirectoryTests.oauth, manualExpiryDays: nil)
        #expect(directory.entries.count == 2)

        try directory.removeCredential()

        #expect(try store.load() == nil)
        #expect(directory.entries.map(\.id) == ["typed.example.invalid"])
        #expect(SettingsCredentialRow.make(summary: directory.credential, banner: directory.credentialBanner).actions == [.connect])
    }

    // MARK: Acknowledgements

    @Test func everyAcknowledgementLoadsItsBundledLicenceText() {
        #expect(AcknowledgementsView.entries.map(\.name) == ["SwiftTerm", "Symbols Nerd Font Mono", "Portty desktop viewer"])
        #expect(Set(AcknowledgementsView.entries.flatMap(\.resources))
            == ["SwiftTerm-LICENSE", "SymbolsNerdFontMono-LICENSE", "NerdFonts-GlyphSets", "PorttyViewer-LICENSE"])
        for entry in AcknowledgementsView.entries {
            let text = AcknowledgementsView.text(for: entry)
            #expect(text?.isEmpty == false, "\(entry.name) licence text missing from the app bundle")
        }
    }

    @Test func glyphSetTextSaysFontLogosWasRemoved() throws {
        let symbols = try #require(AcknowledgementsView.entries.first { $0.name == "Symbols Nerd Font Mono" })
        let text = try #require(AcknowledgementsView.text(for: symbols))
        #expect(text.contains("Font Logos"))
        #expect(text.contains("removed"))
    }

    // MARK: Font size

    @Test func fontSizeStepperWritesTheClampedDeviceSize() throws {
        let suite = "SettingsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(SettingsView.fontSize(defaults: defaults) == 14)
        TerminalFontSize.setDeviceSize(18, defaults: defaults)
        #expect(SettingsView.fontSize(defaults: defaults) == 18)
        #expect(TerminalFontSize.deviceSize(defaults: defaults) == 18)
        TerminalFontSize.setDeviceSize(40, defaults: defaults)
        #expect(TerminalFontSize.deviceSize(defaults: defaults) == 32)
        TerminalFontSize.setDeviceSize(3, defaults: defaults)
        #expect(TerminalFontSize.deviceSize(defaults: defaults) == 8)
    }
}
