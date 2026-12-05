import Foundation
import PorttyKit
import SwiftUI
import Testing
import UIKit
@testable import Portty

/// Plan 04-08: the window's WorkspaceModel owns the desktop's model and web view, so a container swap keeps the page
/// and its connection, Back to Macs ends both, and scene phase and network wakes reach the page (CONTEXT D-01, D-05).
/// Serialized: the hosted test finds its window in the shared SceneRegistry.
@MainActor
@Suite("DesktopWorkspaceTests", .serialized)
struct DesktopWorkspaceTests {
    private static let host = try! MacHost("mac.example.invalid")
    private static let ref = SurfaceRef(host: host, kind: .desktop)

    /// A desktop-only Mac that answers the page's hello (fixture) and then takes every frame without a word. One
    /// backend instance for every call, so its counters see every mint, open and close.
    private static func directory() throws -> (HostDirectory, ScriptedMacBackend) {
        let backend = ScriptedMacBackend(script: MacScript(
            probe: MacProbe(sessions: [], desktopAlways: true), sessionCaps: [:], desktopCap: "SCRIPTED-DESKTOP-CAP-04e8",
            terminal: [],
            desktop: [
                .expectClient("hello", { DesktopSliceTests.frameType($0) == "hello" }),
                .server(.text(try DesktopSliceTests.fixtureFrame("hello-server"))),
            ] + (0..<500).map { _ in ScriptStep.expectClient("any", { _ in true }) }))
        return (HostDirectory { _ in backend }, backend)
    }

    private func wait(_ timeout: Duration = .seconds(30), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    /// The page's commands only (init, suspend, resume, wake...), from everything the model posts.
    private static func recordCommands(_ model: DesktopSessionModel) -> () -> [String] {
        var posted: [String] = []
        model.post = { posted.append($0) }
        return {
            posted.compactMap { json in
                let fields = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
                return fields?["t"] as? String == "cmd" ? fields?["c"] as? String : nil
            }
        }
    }

    private static func hasSplit(_ controller: UIViewController?) -> Bool {
        guard let controller else { return false }
        return controller is UISplitViewController || controller.children.contains { hasSplit($0) }
    }

    /// RESEARCH Pitfall 3: the split view and the stack swap in a real window with a desktop open; the same model and
    /// web view survive, and the Mac sees one mint and one signalling open.
    @Test func desktopSwapKeepsConnection() async throws {
        let (directory, backend) = try Self.directory()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.traitOverrides.horizontalSizeClass = .regular
        let before = Set(SceneRegistry.shared.all.map(ObjectIdentifier.init))
        window.rootViewController = UIHostingController(
            rootView: WorkspaceRoot(window: .constant(WindowValue()), directory: directory))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let isNew = { (model: WorkspaceModel) in !before.contains(ObjectIdentifier(model)) }
        #expect(await wait { SceneRegistry.shared.all.contains(where: isNew) })
        let workspace = try #require(SceneRegistry.shared.all.first(where: isNew))
        defer { workspace.close() }

        workspace.open(Self.ref)
        let desktop = try #require(workspace.desktop(for: Self.ref))
        #expect(await wait { Self.hasSplit(window.rootViewController) && desktop.web.webView.window === window })
        // The page's first signal.open reached the Mac.
        #expect(await wait { backend.desktopOpenCount == 1 })

        window.traitOverrides.horizontalSizeClass = .compact
        #expect(await wait { !Self.hasSplit(window.rootViewController) && desktop.web.webView.window === window })
        window.traitOverrides.horizontalSizeClass = .regular
        #expect(await wait { Self.hasSplit(window.rootViewController) && desktop.web.webView.window === window })
        try await Task.sleep(for: .milliseconds(500))

        let after = try #require(workspace.desktop(for: Self.ref))
        #expect(after.model === desktop.model)
        #expect(after.web === desktop.web)
        #expect(desktop.web.webView.navigationDelegate != nil)
        #expect(backend.desktopMintCount == 1)
        #expect(backend.desktopOpenCount == 1)
        #expect(backend.desktopCloseCount == 0)
        #expect(desktop.model.status != .reconnecting)
    }

    /// T-04-20: Back to Macs closes the relay and ends the page; opening the desktop again builds a fresh host.
    @Test func clearStopsAndTearsDown() async throws {
        let (directory, backend) = try Self.directory()
        let workspace = WorkspaceModel(directory: directory)
        workspace.open(Self.ref)
        let first = try #require(workspace.desktop(for: Self.ref))
        let window = try DesktopSliceTests.show(first.web)
        defer { window.isHidden = true }
        #expect(await wait { backend.desktopOpenCount == 1 })

        workspace.clearSurface()
        #expect(first.web.webView.navigationDelegate == nil)
        #expect(await wait { backend.desktopCloseCount == 1 })
        // A screen popping away still gets the stopped handle, and it starts nothing.
        #expect(workspace.desktop(for: Self.ref)?.web === first.web)

        workspace.open(Self.ref)
        let second = try #require(workspace.desktop(for: Self.ref))
        #expect(second.web !== first.web)
        #expect(second.model !== first.model)
        #expect(second.web.webView.navigationDelegate != nil)
        workspace.close()
        #expect(second.web.webView.navigationDelegate == nil)
    }

    /// WR-04: a window root that disappears (close) and appears again gets a fresh desktop, not the torn-down page; an
    /// activate with no close in between keeps the running one.
    @Test func reappearAfterCloseRebuildsTheDesktop() async throws {
        let (directory, _) = try Self.directory()
        let workspace = WorkspaceModel(directory: directory)
        workspace.activate()
        workspace.open(Self.ref)
        let first = try #require(workspace.desktop(for: Self.ref))
        workspace.activate()
        #expect(workspace.desktop(for: Self.ref)?.web === first.web)
        #expect(workspace.desktopGeneration == 0)

        workspace.close()
        #expect(first.web.webView.navigationDelegate == nil)
        workspace.activate()
        let second = try #require(workspace.desktop(for: Self.ref))
        #expect(second.model !== first.model)
        #expect(second.web !== first.web)
        #expect(second.web.webView.navigationDelegate != nil)
        #expect(workspace.desktopGeneration == 1)
        workspace.close()
    }

    /// CONTEXT D-05: inactive forwards nothing; background suspends the page and the first active after it resumes it.
    @Test func desktopScenePhases() async throws {
        let (directory, _) = try Self.directory()
        let workspace = WorkspaceModel(directory: directory)
        workspace.open(Self.ref)
        let desktop = try #require(workspace.desktop(for: Self.ref))
        let commands = Self.recordCommands(desktop.model)
        let lifecycle: Set = ["suspend", "resume", "wake"]
        let seen = { commands().filter(lifecycle.contains) }

        workspace.scene(.inactive)
        #expect(seen().isEmpty)
        workspace.scene(.background)
        #expect(seen() == ["suspend"])
        workspace.scene(.inactive)
        workspace.scene(.active)
        #expect(seen() == ["suspend", "resume"])
        workspace.scene(.active)
        #expect(seen() == ["suspend", "resume"])
        workspace.close()
    }

    /// The app-wide network monitor reaches the desktop of every live window.
    @Test func registryWakesDesktops() async throws {
        let one = WorkspaceModel(directory: try Self.directory().0)
        let two = WorkspaceModel(directory: try Self.directory().0)
        one.activate()
        two.activate()
        one.open(Self.ref)
        two.open(Self.ref)
        let first = Self.recordCommands(try #require(one.desktop(for: Self.ref)).model)
        let second = Self.recordCommands(try #require(two.desktop(for: Self.ref)).model)
        SceneRegistry.shared.wakeAll(.network)
        #expect(first().filter { $0 == "wake" }.count == 1)
        #expect(second().filter { $0 == "wake" }.count == 1)
        one.close()
        two.close()
    }

    // MARK: Haptics, launch timing and the activity banner (CONTEXT D-18, D-21, D-22)

    private static func model(
        haptics: any HapticSink = ActivityAndHapticTests.RecordingHaptics(), timing: LaunchTiming = LaunchTiming(sink: { _ in })
    ) throws -> DesktopSessionModel {
        DesktopSessionModel(host: host, backend: try directory().1, haptics: haptics, timing: timing)
    }

    /// Success only when Back online follows the Reconnecting banner; warning once per final state; nothing per attempt.
    @Test func desktopHaptics() throws {
        let haptics = ActivityAndHapticTests.RecordingHaptics()
        let model = try Self.model(haptics: haptics)
        model.apply(.status(.connecting))
        model.apply(.status(.streaming))
        #expect(haptics.requests.isEmpty)
        model.apply(.status(.reconnecting))
        model.apply(.status(.reconnecting))
        #expect(haptics.requests.isEmpty)
        model.apply(.status(.streaming))
        #expect(haptics.requests == [.success])
        model.apply(.status(.desktopOff))
        model.apply(.status(.desktopOff))
        #expect(haptics.requests == [.success, .warning])
    }

    @Test func keyRowHaptics() throws {
        let haptics = ActivityAndHapticTests.RecordingHaptics()
        let model = try Self.model(haptics: haptics)  // the input holds it weakly
        let input = DesktopKeyInput(model: model)
        input.keyRow.button(for: .escape).sendActions(for: .touchUpInside)
        input.keyRow.button(for: .left).sendActions(for: .touchUpInside)
        #expect(haptics.requests == [.impact, .impact])
        for key in [DesktopRowKey.ctrl, .opt, .cmd] {
            input.keyRow.button(for: key).sendActions(for: .touchUpInside)
        }
        #expect(haptics.requests == [.impact, .impact, .selection, .selection, .selection])
        withExtendedLifetime(model) {}
    }

    @Test func firstPictureEndsLaunchTiming() throws {
        var lines: [String] = []
        // Its own start: the test host can be over the 60 s cap by the time this suite runs.
        let timing = LaunchTiming(processStart: Date(), sink: { lines.append($0) })
        timing.arm()
        let model = try Self.model(timing: timing)
        model.apply(.picture(true))
        model.apply(.picture(false))
        model.apply(.picture(true))
        #expect(lines.count == 1)
        #expect(lines.first?.hasSuffix(" ms desktop") == true)
    }

    /// UI-SPEC Overlay stacking: the activity banner comes after the Phase 3 banners, at most two in all, and none while
    /// reconnecting.
    @Test func activityBannerSlot() {
        func shows(_ status: DesktopSessionModel.Status, backOnline: Bool = false, slow: Bool = false, held: Bool = false,
                   stillTrying: Bool = false) -> Bool {
            DesktopPresentation.make(
                status: status, hasPicture: true, stillTrying: stillTrying, backOnline: backOnline, macName: "mac",
                slow: slow, heldAtMac: held
            ).showsActivityBanner
        }
        #expect(shows(.live))
        #expect(shows(.live, slow: true))
        #expect(shows(.live, backOnline: true))
        #expect(!shows(.live, slow: true, held: true))
        #expect(!shows(.live, backOnline: true, slow: true))
        #expect(!shows(.reconnecting))
        #expect(!shows(.reconnecting, stillTrying: true))
        #expect(!shows(.unreachable))
    }
}
