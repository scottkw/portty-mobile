import Foundation
import PorttyKit
import Testing
@testable import Portty

@MainActor
@Suite("AddMacsTests")
struct AddMacsTests {
    // Format-only fakes; no real key or secret.
    static let oauth = TailscaleCredential.oauthClient(id: "kFAKECLIENT1234", secret: "tskey-client-FAKE-SECRETVALUE")
    static let expiry = HostDirectoryTests.now.addingTimeInterval(30 * 86_400)

    static func make(
        _ tailscale: any TailscaleDirectory,
        store: InMemoryCredentialStore = InMemoryCredentialStore()
    ) -> HostDirectory {
        HostDirectory(
            makeBackend: { FakeMacs().backend($0) },
            credentialStore: store,
            cacheFile: nil,
            makeDirectory: { _ in tailscale },
            tailscaleInterfaceUp: { true },
            now: { HostDirectoryTests.now },
            calendar: HostDirectoryTests.calendar
        )
    }

    static let accepting = ScriptedTailscaleDirectory(devicesResult: .success([]), expiry: expiry)
    static let rejecting = ScriptedTailscaleDirectory(devicesResult: .failure(.credentialRejected), expiry: nil)
    static let unreachable = ScriptedTailscaleDirectory(devicesResult: .failure(.transient("offline")), expiry: nil)
    static let noExpiry = ScriptedTailscaleDirectory(devicesResult: .success([]), expiry: nil)

    // MARK: Form model

    @Test func connectStaysDisabledUntilEveryRequiredFieldHasText() {
        let draft = AddMacsDraft()
        let model = CredentialFormModel(directory: Self.make(Self.accepting), kind: .oauthClient, replacing: false, draft: draft)
        #expect(!model.canSubmit)
        draft.clientID = "kFAKECLIENT1234"
        #expect(!model.canSubmit)
        draft.clientSecret = "   \n"
        #expect(!model.canSubmit)
        draft.clientSecret = "tskey-client-FAKE-SECRETVALUE"
        #expect(model.canSubmit)

        let key = CredentialFormModel(directory: Self.make(Self.accepting), kind: .apiKey, replacing: false, draft: AddMacsDraft())
        #expect(!key.canSubmit)
        key.draft.apiKey = " tskey-api-kFAKEKEYID-FAKEKEYSECRET "
        #expect(key.canSubmit)
    }

    @Test func submitTrimsAndSavesOnlyAfterTailscaleAccepts() async throws {
        let store = InMemoryCredentialStore()
        let draft = AddMacsDraft()
        draft.clientID = "  kFAKECLIENT1234\n"
        draft.clientSecret = "\ttskey-client-FAKE-SECRETVALUE  "
        let model = CredentialFormModel(directory: Self.make(Self.accepting, store: store), kind: .oauthClient,
                                        replacing: false, draft: draft)
        await model.submit()
        #expect(model.didConnect)
        #expect(model.errorText == nil)
        #expect(try store.load()?.credential == Self.oauth)
    }

    @Test(arguments: [TailscaleCredential.Kind.oauthClient, .apiKey])
    func rejectedShowsTheKindsCopyAndKeepsWhatWasTyped(kind: TailscaleCredential.Kind) async throws {
        let store = InMemoryCredentialStore()
        let draft = AddMacsDraft()
        draft.clientID = "kFAKECLIENT1234"
        draft.clientSecret = "tskey-client-FAKE-SECRETVALUE"
        draft.apiKey = "tskey-api-kFAKEKEYID-FAKEKEYSECRET"
        let model = CredentialFormModel(directory: Self.make(Self.rejecting, store: store), kind: kind, replacing: false, draft: draft)
        await model.submit()
        #expect(!model.didConnect)
        #expect(model.errorText == (kind == .oauthClient
            ? "Tailscale didn't accept this client. Check the ID and secret, and that it can read devices."
            : "Tailscale didn't accept this key. Check that you copied all of it and that it hasn't expired."))
        #expect(draft.clientID == "kFAKECLIENT1234")
        #expect(draft.clientSecret == "tskey-client-FAKE-SECRETVALUE")
        #expect(draft.apiKey == "tskey-api-kFAKEKEYID-FAKEKEYSECRET")
        #expect(try store.load() == nil)
    }

    @Test func unreachableShowsTheNetworkCopy() async throws {
        let store = InMemoryCredentialStore()
        let model = CredentialFormModel(directory: Self.make(Self.unreachable, store: store), kind: .apiKey,
                                        replacing: false, draft: AddMacsDraft())
        model.draft.apiKey = "tskey-api-kFAKEKEYID-FAKEKEYSECRET"
        await model.submit()
        #expect(model.errorText == "Couldn't reach Tailscale. Check your connection and try again.")
        #expect(!model.didConnect)
        #expect(try store.load() == nil)
    }

    @Test func noExpiryFromTailscaleAsksForTheDaysThenSavesWithThem() async throws {
        let store = InMemoryCredentialStore()
        let model = CredentialFormModel(directory: Self.make(Self.noExpiry, store: store), kind: .apiKey,
                                        replacing: false, draft: AddMacsDraft())
        model.draft.apiKey = "tskey-api-kFAKEKEYID-FAKEKEYSECRET"
        #expect(!model.showsDaysField)
        await model.submit()
        #expect(model.showsDaysField)
        #expect(model.errorText == nil)
        #expect(!model.didConnect)
        #expect(try store.load() == nil)

        model.draft.expiryDays = 30
        await model.submit()
        #expect(model.didConnect)
        #expect(try store.load()?.expiresAt == Self.expiry)
    }

    @Test func whileSubmittingItIsBusyAndCannotSubmitAgain() async throws {
        let model = CredentialFormModel(directory: Self.make(FakeTailscale(.success([]), delay: .milliseconds(300))),
                                        kind: .oauthClient, replacing: false, draft: AddMacsDraft())
        model.draft.clientID = "kFAKECLIENT1234"
        model.draft.clientSecret = "tskey-client-FAKE-SECRETVALUE"
        let submit = Task { await model.submit() }
        #expect(await wait { model.isBusy })
        #expect(!model.canSubmit)
        await submit.value
        #expect(!model.isBusy)
        #expect(model.didConnect)
        #expect(model.canSubmit)
    }

    @Test func aRejectedReplacementKeepsTheStoredCredentialAndTheTypedKey() async throws {
        let store = InMemoryCredentialStore()
        try store.save(StoredCredential(credential: Self.oauth, expiresAt: nil, expirySource: nil))
        let directory = Self.make(Self.rejecting, store: store)
        let model = CredentialFormModel(directory: directory, kind: .apiKey, replacing: true, draft: AddMacsDraft())
        model.draft.apiKey = "tskey-api-kFAKEKEYID-FAKEKEYSECRET"
        await model.submit()
        #expect(model.errorText?.hasPrefix("Tailscale didn't accept this key.") == true)
        #expect(model.draft.apiKey == "tskey-api-kFAKEKEYID-FAKEKEYSECRET")
        #expect(try store.load()?.credential == Self.oauth)
        #expect(directory.credential?.kind == .oauthClient)
    }

    @Test func aSecondModelOnTheSameDraftSeesWhatTheFirstTyped() {
        let directory = Self.make(Self.accepting)
        let draft = AddMacsDraft()
        let first = CredentialFormModel(directory: directory, kind: .oauthClient, replacing: false, draft: draft)
        first.draft.clientID = "kFAKECLIENT1234"
        first.draft.clientSecret = "tskey-client-FAKE-SECRETVALUE"
        let second = CredentialFormModel(directory: directory, kind: .oauthClient, replacing: false, draft: draft)
        #expect(second.draft.clientID == "kFAKECLIENT1234")
        #expect(second.draft.clientSecret == "tskey-client-FAKE-SECRETVALUE")
        #expect(second.canSubmit)
    }

    // MARK: Sheet

    @Test func typedValuesSurviveSwitchingBetweenOptions() {
        let directory = Self.make(Self.accepting)
        let draft = AddMacsDraft()
        CredentialFormModel(directory: directory, kind: .oauthClient, replacing: false, draft: draft).draft.clientID = "kFAKECLIENT1234"
        draft.clientSecret = "tskey-client-FAKE-SECRETVALUE"
        CredentialFormModel(directory: directory, kind: .apiKey, replacing: false, draft: draft).draft.apiKey = "tskey-api-kFAKEKEYID-FAKEKEYSECRET"
        draft.macName = "studio"
        let back = CredentialFormModel(directory: directory, kind: .oauthClient, replacing: false, draft: draft)
        #expect(back.draft.clientID == "kFAKECLIENT1234")
        #expect(back.draft.clientSecret == "tskey-client-FAKE-SECRETVALUE")
        #expect(CredentialFormModel(directory: directory, kind: .apiKey, replacing: false, draft: draft).draft.apiKey
            == "tskey-api-kFAKEKEYID-FAKEKEYSECRET")
        #expect(draft.macName == "studio")
    }

    @Test func typedNameMessagesMatchTheSpec() {
        #expect(TypedMacForm.message(.empty) == "Enter your Mac's name.")
        #expect(TypedMacForm.message(.invalid) == "Use the full name, like \(AddMacsSheet.exampleName).")
        #expect(TypedMacForm.message(.duplicate) == "That Mac is already in your list.")
    }

    @Test func sheetListsThreeOptionsOrOneConnectedRow() {
        let none = AddMacsSheet.options(hasCredential: false)
        #expect(none == [.oauthClient, .apiKey, .typedName])
        #expect(none.map(\.title) == ["Tailscale OAuth client", "Tailscale API key", "Type a Mac name"])
        #expect(none.map(\.subtitle) == [
            "Recommended. Finds your online Macs automatically and doesn't expire.",
            "Finds your Macs automatically. Expires after at most 90 days.",
            "Works with no Tailscale key. Use a name like \(AddMacsSheet.exampleName).",
        ])
        let connected = AddMacsSheet.options(hasCredential: true)
        #expect(connected == [.connected, .typedName])
        #expect(connected.first?.title == "Tailscale connected")
        #expect(connected.first?.subtitle == "Manage in Settings")
    }

    /// Polls until `condition` holds. The deadline only bounds a failure: the full parallel run shares one main actor,
    /// so a state change can take several seconds to land (5 s timed out there).
    private func wait(_ timeout: Duration = .seconds(60), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }
}
