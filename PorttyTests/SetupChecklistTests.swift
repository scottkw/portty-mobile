import Foundation
import PorttyKit
import Testing
@testable import Portty

@MainActor
@Suite("SetupChecklistTests")
struct SetupChecklistTests {
    private static let key = "setUpComplete"

    private nonisolated static func ok(sessions: Int, desktop: Bool = false) -> Result<MacProbe, MacBackendError> {
        .success(MacProbe(sessions: (0..<sessions).map {
            SessionMeta(id: "s\($0)", name: "s\($0)", status: "running", url: "https://x.example.invalid:7444/sessions/s\($0)")
        }, desktopAlways: desktop))
    }

    /// A fresh defaults suite per test, so no test marks the host app as set up.
    private func defaults() -> UserDefaults {
        let name = "SetupChecklistTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func make(_ macs: FakeMacs, defaults: UserDefaults?, interfaceUp: Bool = true) -> HostDirectory {
        HostDirectory(
            makeBackend: { macs.backend($0) },
            credentialStore: InMemoryCredentialStore(),
            cacheFile: nil,
            makeDirectory: { _ in ScriptedTailscaleDirectory(devicesResult: .success([]), expiry: nil) },
            tailscaleInterfaceUp: { interfaceUp },
            interfaceReReadDelay: .milliseconds(10),
            now: Date.init,
            calendar: .current,
            setupDefaults: defaults
        )
    }

    private func probed(_ answer: Result<MacProbe, MacBackendError>, defaults: UserDefaults?) async throws -> HostDirectory {
        let macs = FakeMacs()
        macs["studio.uitest.invalid"] = answer
        let directory = make(macs, defaults: defaults)
        try directory.addTyped("studio.uitest.invalid")
        await directory.refresh()
        return directory
    }

    @Test(arguments: [SetupChecklistTests.ok(sessions: 1), SetupChecklistTests.ok(sessions: 0, desktop: true)])
    func aPorttyAnswerWithSomethingSharedSetsTheFlag(answer: Result<MacProbe, MacBackendError>) async throws {
        let defaults = defaults()
        let directory = try await probed(answer, defaults: defaults)
        #expect(directory.isSetUp)
        #expect(defaults.bool(forKey: Self.key))
    }

    @Test(arguments: [
        Result<MacProbe, MacBackendError>.failure(.otherAccount), .failure(.notPortty(status: 404)),
        SetupChecklistTests.ok(sessions: 0), .failure(.unreachable(.refused)), .failure(.unreachable(.timeout)),
    ])
    func anyOtherAnswerLeavesItUnset(answer: Result<MacProbe, MacBackendError>) async throws {
        let defaults = defaults()
        let directory = try await probed(answer, defaults: defaults)
        #expect(!directory.isSetUp)
        #expect(defaults.object(forKey: Self.key) == nil)
    }

    @Test func theStoredFlagIsReadAtLaunchAndNeverCleared() async throws {
        let defaults = defaults()
        defaults.set(true, forKey: Self.key)
        let directory = try await probed(.failure(.otherAccount), defaults: defaults)
        #expect(directory.isSetUp)
        #expect(defaults.bool(forKey: Self.key))
    }

    @Test func withoutDefaultsNothingIsWritten() async throws {
        let before = UserDefaults.standard.object(forKey: Self.key) as? Bool
        let directory = try await probed(SetupChecklistTests.ok(sessions: 1), defaults: nil)
        #expect(directory.isSetUp)
        let demo = HostDirectory.demo()
        await demo.refresh()
        #expect(UserDefaults.standard.object(forKey: Self.key) as? Bool == before)
    }

    @Test func answersFollowHostListOrderAndRowOneTheInterface() async throws {
        let macs = FakeMacs()
        macs["zed.uitest.invalid"] = .failure(.otherAccount)
        macs["attic.uitest.invalid"] = SetupChecklistTests.ok(sessions: 2)
        let directory = make(macs, defaults: nil, interfaceUp: false)
        try directory.addTyped("zed.uitest.invalid")
        try directory.addTyped("attic.uitest.invalid")
        await directory.refresh()
        #expect(directory.answers.map(\.displayName) == ["attic", "zed"])
        #expect(directory.checklistRows.map(\.kind) == [.needsAttention, .done, .done, .done])
        #expect(directory.checklistRows[3].statusLine == "attic shares 2 sessions.")
    }

    @Test func refreshInterfaceFollowsTheDevice() {
        nonisolated(unsafe) var up = false
        let directory = HostDirectory(
            makeBackend: { FakeMacs().backend($0) }, credentialStore: InMemoryCredentialStore(), cacheFile: nil,
            makeDirectory: { _ in ScriptedTailscaleDirectory(devicesResult: .success([]), expiry: nil) },
            tailscaleInterfaceUp: { up }, now: Date.init, calendar: .current)
        #expect(!directory.tailscaleUp)
        up = true
        directory.refreshInterface()
        #expect(directory.tailscaleUp)
    }

    // MARK: Row copy (UI-SPEC checklist table)

    @Test func rowCopyFollowsTheTable() {
        let rows = ChecklistRow.make([.needsAttention(mac: nil), .needsAttention(mac: "studio"), .needsAttention(mac: "studio"),
                                      .needsAttention(mac: "studio")])
        #expect(rows.map(\.action) == [.getTailscale, nil, .getPortty, nil])
        #expect(rows[1].statusLine == "studio uses a different Tailscale account. Sign this device in to the Mac's account in the Tailscale app.")
        #expect(rows[2].statusLine == "studio didn't answer like a Mac running Portty. Install or update Portty on the Mac.")
        #expect(rows[0].accessibilityLabel == "Step 1 of 4, Tailscale is connected on this device, Needs attention. Install the Tailscale app, sign in with the same account as your Mac, and turn it on.")
        #expect(ChecklistRow.Action.getTailscale.url.absoluteString == "https://apps.apple.com/app/id1470499037")
        #expect(ChecklistRow.Action.getPortty.url.absoluteString == "https://portty.app")
    }

    @Test(arguments: [(Optional(1), "studio shares 1 session."), (3, "studio shares 3 sessions."),
                      (nil, "studio has Always-available desktop on.")])
    func stepFourCountsSessions(sessions: Int?, line: String) {
        let row = ChecklistRow.make([.done(mac: nil, sessions: nil), .notCheckedYet, .checking, .done(mac: "studio", sessions: sessions)])
        #expect(row[3].statusLine == line)
        #expect(row[3].action == nil)
        #expect(row[0].statusLine == "Connected to your tailnet.")
        #expect(row[1].statusLine == "Checked when Portty reaches a Mac.")
        #expect(row[2].statusWord == "Checking")
    }
}
