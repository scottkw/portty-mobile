#if GUEST_LINKS
import Foundation
import PorttyKit
import Security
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
        #expect(workspace.compactPath == [.guest])
        #expect(workspace.guest?.model.desktopMode == .guest(try GuestSessionTests.link()))
        #expect(workspace.windowTitle == WorkspaceModel.WindowTitle(title: "Desktop", subtitle: try GuestSessionTests.link().displayName))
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

    /// A compact WorkspaceRoot window and its model, found by its own window id (other windows register too). On
    /// iPhone it may start on the app-wide history's last surface (AppRouter.shared), left by earlier tests.
    private func compactWindow(_ backend: ScriptedMacBackend) async throws -> (UIWindow, WorkspaceModel) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.traitOverrides.horizontalSizeClass = .compact
        let id = UUID()
        window.rootViewController = UIHostingController(
            rootView: WorkspaceRoot(window: .constant(WindowValue(id: id, surface: nil)), directory: HostDirectory { _ in backend }))
        window.makeKeyAndVisible()
        let isOurs = { (model: WorkspaceModel) in model.windowID == id }
        #expect(await wait { SceneRegistry.shared.all.contains(where: isOurs) })
        return (window, try #require(SceneRegistry.shared.all.first(where: isOurs)))
    }

    /// How many screens the window's compact stack holds (the list counts as one).
    private static func stackDepth(_ controller: UIViewController?) -> Int? {
        guard let controller else { return nil }
        if let stack = controller as? UINavigationController { return stack.viewControllers.count }
        return controller.children.lazy.compactMap { stackDepth($0) }.first
    }

    /// A guest link opened while the compact stack shows an own surface replaces that screen with the guest page.
    /// Popping the surface and pushing the guest as two navigation changes in one update dropped the page or crashed
    /// SwiftUI ("Can't remove more items from a collection than it contains").
    @Test func guestReplacesAPushedSurface() async throws {
        let backend = GuestSessionTests.backend([.waiting])
        let (window, workspace) = try await compactWindow(backend)
        defer { window.isHidden = true }
        defer { workspace.close() }
        let ref = SurfaceRef(host: try MacHost("mac.example.invalid"), kind: .session(id: "a"))
        workspace.open(ref)
        #expect(await wait { Self.stackDepth(window.rootViewController) == 2 })

        try Self.openGuest(workspace, backend)
        let guest = try #require(workspace.guest)
        #expect(await wait(.seconds(10)) { guest.web.webView.window === window })
        #expect(Self.stackDepth(window.rootViewController) == 2)
        #expect(workspace.surface == nil)

        // And back: an own surface replaces the guest the same way.
        workspace.open(ref)
        #expect(await wait(.seconds(10)) { guest.web.webView.window == nil && Self.stackDepth(window.rootViewController) == 2 })
        #expect(workspace.guest == nil)
    }

    /// Plan 05-10: Connect on a share-sheet link while the compact stack shows a pushed terminal or desktop (a relaunch
    /// restores the last surface on iPhone) shows the guest page instead of crashing or dropping it.
    @Test(.enabled(if: guestKeychainUsable, "unsigned build: run with CODE_SIGN_IDENTITY=- to use the Keychain"),
          arguments: [SurfaceRef.Kind.session(id: "a"), .desktop])
    func pendingLinkReplacesAPushedSurface(_ kind: SurfaceRef.Kind) async throws {
        let service = "app.portty.mobile.tests.\(UUID().uuidString)"
        let store = GuestLinkStore(service: service)
        defer { SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary) }
        let backend = GuestSessionTests.backend([.waiting])
        let (window, workspace) = try await compactWindow(backend)
        defer { window.isHidden = true }
        defer { workspace.close() }
        workspace.open(SurfaceRef(host: try MacHost("mac.example.invalid"), kind: kind))
        #expect(await wait { Self.stackDepth(window.rootViewController) == 2 })

        try store.savePending(try GuestSessionTests.link())
        let links = GuestLinks(store: store, makeBackend: { _ in backend })
        #expect(workspace.guest == nil)
        try links.connectPending(in: workspace)
        let guest = try #require(workspace.guest)
        #expect(await wait(.seconds(10)) { guest.web.webView.window === window })
        #expect(Self.stackDepth(window.rootViewController) == 2)
        #expect(workspace.surface == nil)
        #expect(links.pending == nil)
        #expect(links.recents.map(\.link) == [try GuestSessionTests.link()])
    }

    /// The compact stack pushes the guest and the detail column shows it at regular width; swapping between them keeps
    /// the one page and its one connection (RESEARCH Pitfall 3).
    @Test func guestSurvivesSizeClassSwap() async throws {
        let backend = GuestSessionTests.backend([.waiting])
        let (window, workspace) = try await compactWindow(backend)
        defer { window.isHidden = true }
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
