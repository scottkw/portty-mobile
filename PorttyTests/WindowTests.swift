import Foundation
import PorttyKit
import Testing
import UIKit
@testable import Portty

/// Plan 04-02: the drag-out payload, the activity a new window continues, and each window's title (CONTEXT D-03,
/// D-04; UI-SPEC Sidebar and windows).
@MainActor
@Suite("WindowTests")
struct WindowTests {
    private static let host = try! MacHost("mac.example.invalid")
    private static let session = SurfaceRef(host: host, kind: .session(id: "a"))
    private static let desktop = SurfaceRef(host: host, kind: .desktop)

    /// A Mac sharing session "a" named "name-a". Nothing here connects.
    private static func directory() -> HostDirectory {
        let script = MacScript(
            probe: MacProbe(sessions: [
                SessionMeta(id: "a", name: "name-a", status: "running", url: "https://mac.example.invalid:7444/sessions/a"),
            ], desktopAlways: true),
            sessionCaps: ["a": "CAP-a"], desktopCap: nil, terminal: [], desktop: [])
        return HostDirectory { _ in ScriptedMacBackend(script: script) }
    }

    @Test func dragProviderCarriesOnlyTheSurface() {
        let activity = WindowOpener.activity(for: Self.session)
        #expect(activity.activityType == "app.portty.mobile.surface")
        #expect(activity.userInfo?.count == 1)
        let data = activity.userInfo?["surface"] as? Data
        #expect(data.flatMap(SurfaceRef.decode) == Self.session)
        #expect(!activity.isEligibleForHandoff && !activity.isEligibleForSearch && !activity.isEligibleForPrediction)
        #expect(activity.webpageURL == nil && activity.title == nil)
        #expect(WindowOpener.itemProvider(for: Self.session).canLoadObject(ofClass: NSUserActivity.self))
    }

    @Test func continueActivityOpensSurface() {
        let workspace = WorkspaceModel(directory: Self.directory())
        let foreign = NSUserActivity(activityType: "com.example.other")
        foreign.userInfo = ["surface": Self.desktop.encoded()]
        workspace.open(activity: foreign)
        #expect(workspace.surface == nil)

        let garbage = NSUserActivity(activityType: WindowOpener.activityType)
        garbage.userInfo = ["surface": Data("not a surface".utf8)]
        workspace.open(activity: garbage)
        #expect(workspace.surface == nil)

        workspace.open(activity: WindowOpener.activity(for: Self.desktop))
        #expect(workspace.surface == Self.desktop)
        workspace.close()
    }

    @Test func windowTitleFollowsSurface() async throws {
        let directory = Self.directory()
        let workspace = WorkspaceModel(directory: directory)
        #expect(workspace.windowTitle == WorkspaceModel.WindowTitle(title: "Macs", subtitle: nil))

        workspace.open(Self.desktop)
        #expect(workspace.windowTitle == WorkspaceModel.WindowTitle(title: "Desktop", subtitle: "mac"))

        // A Mac not listed yet: the session id stands in for its name.
        let unlisted = WorkspaceModel(directory: directory, surface: Self.session)
        #expect(unlisted.windowTitle == WorkspaceModel.WindowTitle(title: "a", subtitle: "mac"))

        try directory.addTyped(Self.host.fqdn)
        let deadline = ContinuousClock.now + .seconds(10)
        while directory.entries.first?.state != .ready, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(unlisted.windowTitle == WorkspaceModel.WindowTitle(title: "name-a", subtitle: "mac"))
        workspace.close()
        directory.removeTyped(Self.host.fqdn)
    }
}
