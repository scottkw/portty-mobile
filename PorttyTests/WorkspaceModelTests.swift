import Foundation
import PorttyKit
import SwiftUI
import Testing
import UIKit
@testable import Portty

/// Plan 04-01: the window model owns connection lifetime, so selection, Back to Macs, scene phase, the registry and a
/// size-class swap behave as CONTEXT D-01, D-02 and D-05 say. Serialized: the tests count windows in the shared
/// SceneRegistry (the host app's own window is always one of them).
@MainActor
@Suite("WorkspaceModelTests", .serialized)
struct WorkspaceModelTests {
    private static let host = try! MacHost("mac.example.invalid")

    private static func ref(_ id: String) -> SurfaceRef { SurfaceRef(host: host, kind: .session(id: id)) }

    /// A Mac sharing `ids`; every session goes Live at 80x24 and answers each frame with a pong.
    private static func directory(_ recorder: SentRecorder, ids: [String] = ["a", "b"]) -> HostDirectory {
        let script = MacScript(
            probe: MacProbe(sessions: ids.map {
                SessionMeta(id: $0, name: "name-\($0)", status: "running", url: "https://mac.example.invalid:7444/sessions/\($0)")
            }, desktopAlways: false),
            sessionCaps: Dictionary(uniqueKeysWithValues: ids.map { ($0, "CAP-\($0)") }),
            desktopCap: nil,
            terminal: [
                .server(.binary(Data([0x02, 0x00, 0x50, 0x00, 0x18]))),
                .server(.binary(Data([0x20]) + Data(#"{"replay":"full"}"#.utf8))),
                .server(.binary(Data([0x01]) + Data("mac$ ".utf8))),
                .server(.binary(Data([0x20]) + Data(#"{"offset":5}"#.utf8))),
            ] + (0..<200).flatMap { _ in [ScriptStep.expectClient("any", { _ in true }), .server(.binary(Data([0x04])))] },
            desktop: []
        )
        return HostDirectory { _ in RecordingBackend(inner: ScriptedMacBackend(script: script), recorder: recorder) }
    }

    private func wait(_ timeout: Duration = .seconds(30), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    /// Dials (each connect mints once, then dials once).
    private func dials(_ recorder: SentRecorder) -> Int { recorder.resumes.count }
    private func pings(_ recorder: SentRecorder) -> Int { recorder.binaryFrames(startingWith: 0x12).count }
    private func claims(_ recorder: SentRecorder) -> [Data] {
        recorder.binaryFrames(startingWith: 0x11).filter { $0.count >= 6 && $0[$0.startIndex + 5] & 0x01 != 0 }
    }

    private func liveModel(_ workspace: WorkspaceModel, _ ref: SurfaceRef) async throws -> TerminalSessionModel {
        workspace.open(ref)
        let model = try #require(workspace.terminalModel(for: ref))
        #expect(await wait { model.status == .live })
        return model
    }

    @Test func openStartsOneConnection() async throws {
        let recorder = SentRecorder()
        let workspace = WorkspaceModel(directory: Self.directory(recorder))
        _ = try await liveModel(workspace, Self.ref("a"))
        #expect(dials(recorder) == 1)
        workspace.open(Self.ref("a"))
        try await Task.sleep(for: .milliseconds(300))
        #expect(dials(recorder) == 1)
        workspace.close()
    }

    @Test func replacingSurfaceStopsPrevious() async throws {
        let recorder = SentRecorder()
        let workspace = WorkspaceModel(directory: Self.directory(recorder))
        let a = try await liveModel(workspace, Self.ref("a"))
        let b = try await liveModel(workspace, Self.ref("b"))
        #expect(await wait { !a.isRunning })
        #expect(b.isRunning)
        #expect(workspace.surface == Self.ref("b"))
        workspace.close()
    }

    @Test func backToMacsClearsAndStops() async throws {
        let recorder = SentRecorder()
        let workspace = WorkspaceModel(directory: Self.directory(recorder))
        let model = try await liveModel(workspace, Self.ref("a"))
        workspace.clearSurface()
        #expect(workspace.surface == nil)
        #expect(workspace.compactPath.isEmpty)
        #expect(await wait { !model.isRunning })
    }

    /// The compact stack writes its path back on every rebuild: the current value must do nothing.
    @Test func compactPathWritesAreIdempotent() async throws {
        let recorder = SentRecorder()
        let workspace = WorkspaceModel(directory: Self.directory(recorder))
        let model = try await liveModel(workspace, Self.ref("a"))
        workspace.compactPath = [.surface(Self.ref("a"))]
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.isRunning)
        #expect(dials(recorder) == 1)
        workspace.compactPath = []
        #expect(workspace.surface == nil)
        #expect(await wait { !model.isRunning })
    }

    @Test func inactiveDoesNothing() async throws {
        let recorder = SentRecorder()
        let workspace = WorkspaceModel(directory: Self.directory(recorder))
        let model = try await liveModel(workspace, Self.ref("a"))
        let base = pings(recorder)
        workspace.scene(.inactive)
        try await Task.sleep(for: .milliseconds(300))
        #expect(pings(recorder) == base)
        #expect(model.isRunning)
        // A foreground wake on an open socket sends one probe ping.
        workspace.scene(.background)
        #expect(model.isRunning)
        workspace.scene(.active)
        #expect(await wait { pings(recorder) == base + 1 })
        workspace.scene(.active)
        try await Task.sleep(for: .milliseconds(300))
        #expect(pings(recorder) == base + 1)
        workspace.close()
    }

    @Test func registryFansOut() async throws {
        let first = SentRecorder(), second = SentRecorder()
        let one = WorkspaceModel(directory: Self.directory(first))
        let two = WorkspaceModel(directory: Self.directory(second))
        let before = SceneRegistry.shared.count
        one.activate()
        two.activate()
        #expect(SceneRegistry.shared.count == before + 2)
        _ = try await liveModel(one, Self.ref("a"))
        _ = try await liveModel(two, Self.ref("b"))
        let (p1, p2) = (pings(first), pings(second))
        SceneRegistry.shared.wakeAll(.network)
        #expect(await wait { pings(first) > p1 && pings(second) > p2 })
        one.close()
        two.close()

        // No await between the counts, so no other window can come or go in between. The pool drains the references
        // allObjects autoreleases, so releasing the model really frees it.
        var released: WorkspaceModel? = WorkspaceModel(directory: Self.directory(SentRecorder()))
        let withoutIt = autoreleasepool { SceneRegistry.shared.count }
        autoreleasepool {
            released?.activate()
            #expect(SceneRegistry.shared.count == withoutIt + 1)
        }
        released = nil
        #expect(SceneRegistry.shared.count == withoutIt)
    }

    /// UI-SPEC partial row: the open surface's row vanishing keeps the surface; only the highlight clears.
    @Test func vanishedRowKeepsSurface() async throws {
        let recorder = SentRecorder()
        let directory = Self.directory(recorder)
        try directory.addTyped(Self.host.fqdn)
        #expect(await wait { directory.entries.first?.state == .ready })
        let workspace = WorkspaceModel(directory: directory)
        let model = try await liveModel(workspace, Self.ref("a"))
        directory.removeTyped(Self.host.fqdn)
        #expect(directory.entries.isEmpty)
        #expect(workspace.surface == Self.ref("a"))
        #expect(workspace.terminalModel(for: Self.ref("a")) === model)
        #expect(model.isRunning && model.status == .live)
        #expect(dials(recorder) == 1)
        workspace.close()
    }

    /// RESEARCH Pitfall 3 and CONTEXT D-06: the split view and the stack swap in a real window; the same model and
    /// view survive, no new connect happens and no grid claim is sent.
    @Test func sizeClassSwapKeepsConnection() async throws {
        let recorder = SentRecorder()
        let ref = Self.ref("a")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.traitOverrides.horizontalSizeClass = .regular
        let before = Set(SceneRegistry.shared.all.map(ObjectIdentifier.init))
        window.rootViewController = UIHostingController(
            rootView: WorkspaceRoot(window: .constant(WindowValue()), directory: Self.directory(recorder)))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let isNew = { (model: WorkspaceModel) in !before.contains(ObjectIdentifier(model)) }
        #expect(await wait { SceneRegistry.shared.all.contains(where: isNew) })
        let workspace = try #require(SceneRegistry.shared.all.first(where: isNew))
        let model = try await liveModel(workspace, ref)
        #expect(await wait { Self.hasSplit(window.rootViewController) && model.container.window === window })

        window.traitOverrides.horizontalSizeClass = .compact
        #expect(await wait { !Self.hasSplit(window.rootViewController) && model.container.window === window })
        window.traitOverrides.horizontalSizeClass = .regular
        #expect(await wait { Self.hasSplit(window.rootViewController) && model.container.window === window })
        // SwiftUI hosts a slot, never the container: re-parenting it in SwiftUI's update hung the app (terminal-resign-hang).
        #expect(model.container.superview is TerminalSlot)

        #expect(workspace.terminalModel(for: ref) === model)
        #expect(dials(recorder) == 1)
        #expect(model.isRunning && model.status == .live)
        #expect(workspace.compactPath == [.surface(ref)])
        #expect(claims(recorder).isEmpty)
        workspace.close()
    }

    /// A restored window (surface in its scene value) connects the session it shows, with one model and one dial.
    @Test func restoredWindowConnectsTheShownSession() async throws {
        let recorder = SentRecorder()
        let ref = Self.ref("a")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.traitOverrides.horizontalSizeClass = .regular
        let value = WindowValue(surface: ref)
        let before = Set(SceneRegistry.shared.all.map(ObjectIdentifier.init))
        window.rootViewController = UIHostingController(
            rootView: WorkspaceRoot(window: .constant(value), directory: Self.directory(recorder)))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let isNew = { (model: WorkspaceModel) in !before.contains(ObjectIdentifier(model)) }
        #expect(await wait { SceneRegistry.shared.all.contains(where: isNew) })
        let workspace = try #require(SceneRegistry.shared.all.first(where: isNew))
        let model = try #require(workspace.terminalModel(for: ref))
        #expect(await wait { model.status == .live && model.container.window === window })
        try await Task.sleep(for: .milliseconds(500))
        #expect(workspace.terminalModel(for: ref) === model)
        #expect(model.container.window === window)
        #expect(dials(recorder) == 1)
        workspace.close()
    }

    /// A model's views can make SwiftUI re-render while it is built and ask the store for the same session again:
    /// both calls must get one model, or the screen shows one while another runs (found restoring an iPad window).
    @Test func reentrantStoreRequestGetsTheSameModel() {
        let store = TerminalSessionStore()
        let route = SessionRoute(host: Self.host, sessionID: "a", sessionName: "a")
        let backend = RecordingBackend(inner: ScriptedMacBackend(script: .demo), recorder: SentRecorder())
        var inner: TerminalSessionModel?
        let outer = store.model(for: route) {
            inner = store.model(for: route) { backend }
            return backend
        }
        #expect(inner === outer)
        #expect(store.count == 1)
    }

    private static func hasSplit(_ controller: UIViewController?) -> Bool {
        guard let controller else { return false }
        return controller is UISplitViewController || controller.children.contains { hasSplit($0) }
    }
}
