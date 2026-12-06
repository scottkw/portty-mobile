#if GUEST_LINKS
import Foundation
import PorttyKit
import SwiftUI
import Testing
import UIKit
@testable import Portty

/// Plan 05-07: a guest desktop is a memory-only handle on the window's WorkspaceModel. Opening it clears the window's own
/// surface (so the scene value holds none), scene phase reaches it, and every exit tears it down. Nothing reaches a Mac.
@MainActor
@Suite("GuestWorkspaceTests", .serialized)
struct GuestWorkspaceTests {
    private static let ownRef = SurfaceRef(host: try! MacHost("mac.example.invalid"), kind: .desktop)

    private static func workspace() -> WorkspaceModel {
        WorkspaceModel(directory: HostDirectory { _ in GuestSessionTests.backend([]) })
    }

    private static func openGuest(_ workspace: WorkspaceModel, _ backend: ScriptedMacBackend = GuestSessionTests.backend([.waiting])) throws {
        try workspace.openGuest(try GuestSessionTests.link(), backend: backend)
    }

    private func wait(_ timeout: Duration = .seconds(30), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    @Test func openGuestClearsSurfaceAndStaysOutOfSceneStorage() throws {
        let workspace = Self.workspace()
        workspace.open(Self.ownRef)
        let own = try #require(workspace.desktop(for: Self.ownRef))
        try Self.openGuest(workspace)
        #expect(workspace.surface == nil)
        #expect(workspace.compactPath.isEmpty)
        #expect(workspace.guest?.model.desktopMode == .guest(try GuestSessionTests.link()))
        // The own desktop's page ended with its surface.
        #expect(own.web.webView.navigationDelegate == nil)
        workspace.close()
    }

    @Test func guestPageSuspendsOnBackground() throws {
        let workspace = Self.workspace()
        try Self.openGuest(workspace)
        let model = try #require(workspace.guest?.model)
        var posted: [String] = []
        model.post = { posted.append($0) }
        workspace.scene(.inactive)
        #expect(!posted.contains { $0.contains(#""c":"suspend""#) })
        workspace.scene(.background)
        #expect(posted.contains { $0.contains(#""c":"suspend""#) })
        #expect(model.guestEnded == .backgrounded)
        workspace.close()
    }

    @Test func everyExitTearsGuestDown() throws {
        let workspace = Self.workspace()

        try Self.openGuest(workspace)
        var web = try #require(workspace.guest?.web)
        workspace.clearSurface()
        #expect(workspace.guest == nil)
        #expect(web.webView.navigationDelegate == nil)

        try Self.openGuest(workspace)
        web = try #require(workspace.guest?.web)
        workspace.open(Self.ownRef)
        #expect(workspace.guest == nil)
        #expect(workspace.surface == Self.ownRef)
        #expect(web.webView.navigationDelegate == nil)

        try Self.openGuest(workspace)
        web = try #require(workspace.guest?.web)
        workspace.close()
        #expect(workspace.guest == nil)
        #expect(web.webView.navigationDelegate == nil)
    }

    /// The compact stack pushes the guest outside its [SurfaceRef] path and the detail column shows it at regular
    /// width; swapping between them keeps the one page and its one connection (RESEARCH Pitfall 3).
    @Test func guestSurvivesSizeClassSwap() async throws {
        let backend = GuestSessionTests.backend([.waiting])
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.traitOverrides.horizontalSizeClass = .compact
        // Found by its own window id: other suites run in parallel and register windows too.
        let id = UUID()
        window.rootViewController = UIHostingController(
            rootView: WorkspaceRoot(window: .constant(WindowValue(id: id, surface: nil)), directory: HostDirectory { _ in backend }))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let isOurs = { (model: WorkspaceModel) in model.windowID == id }
        #expect(await wait { SceneRegistry.shared.all.contains(where: isOurs) })
        let workspace = try #require(SceneRegistry.shared.all.first(where: isOurs))
        defer { workspace.close() }

        try Self.openGuest(workspace, backend)
        let guest = try #require(workspace.guest)
        #expect(await wait { guest.web.webView.window === window })
        #expect(await wait { backend.guestOpenCount == 1 })

        window.traitOverrides.horizontalSizeClass = .regular
        try await Task.sleep(for: .milliseconds(500))
        #expect(await wait { guest.web.webView.window === window })
        window.traitOverrides.horizontalSizeClass = .compact
        try await Task.sleep(for: .milliseconds(500))
        #expect(await wait { guest.web.webView.window === window })
        try await Task.sleep(for: .milliseconds(500))

        #expect(workspace.guest?.web === guest.web)
        #expect(backend.guestOpenCount == 1)
        #expect(workspace.surface == nil)
    }
}
#endif
