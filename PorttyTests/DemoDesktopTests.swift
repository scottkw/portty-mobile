import Foundation
import PorttyKit
import Synchronization
import Testing
import UIKit
@testable import Portty

/// Every MacBackend call records its name and throws: the demo desktop must call none of them.
private final class SpyBackend: MacBackend {
    private let store = Mutex<[String]>([])
    var calls: [String] { store.withLock { $0 } }
    private func record(_ name: String) -> MacBackendError {
        store.withLock { $0.append(name) }
        return .unsupported(name)
    }

    func probe() async throws -> MacProbe { throw record("probe") }
    func mintSessionCap(sessionID: String) async throws -> Capability { throw record("mintSessionCap") }
    func mintDesktopCap() async throws -> Capability { throw record("mintDesktopCap") }
    func openTerminal(sessionID: String, cap: Capability, resume: UInt64?) async throws -> any WireConnection {
        throw record("openTerminal")
    }
    func openDesktopSignal(cap: Capability) async throws -> any WireConnection { throw record("openDesktopSignal") }
    func sessionInfo(sessionID: String, cap: Capability) async throws -> SessionInfo { throw record("sessionInfo") }
    func pluginConfig(cap: Capability) async throws -> TerminalFont? { throw record("pluginConfig") }
    func openGuestSignal(link: GuestLink) async throws -> any WireConnection { throw record("openGuestSignal") }
    func guestCheck(link: GuestLink) async throws -> GuestCheckResult { throw record("guestCheck") }
}

private final class Posted: Sendable {
    private let store = Mutex<[String]>([])
    var all: [String] { store.withLock { $0 } }
    func append(_ text: String) { store.withLock { $0.append(text) } }
}

/// Demo Mode's desktop through the real bundled page (STORE-03, CONTEXT D-09): the page draws a sample desktop and
/// keeps every input local. No signalling opens and nothing is minted.
@MainActor
@Suite("DemoDesktopTests")
struct DemoDesktopTests {
    private func wait(_ timeout: Duration, until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    private func demoModel(_ backend: SpyBackend) throws -> DesktopSessionModel {
        DesktopSessionModel(host: try MacHost(DemoMac.studio), backend: backend, mode: .demo)
    }

    @Test func demoDesktopShowsPicture() async throws {
        let backend = SpyBackend()
        let model = try demoModel(backend)
        let pageSent = Posted()
        model.onPageMessage = {
            switch $0 {
            case .signalOpen, .signalSend, .signalClose, .check: pageSent.append("\($0)")
            default: break
            }
        }
        let host = ViewerWebHost(model: model)
        let window = try DesktopSliceTests.show(host)
        defer {
            host.tearDown()
            window.isHidden = true
        }

        #expect(await wait(.seconds(15)) { model.hasPicture })
        #expect(model.status == .live)
        #expect(model.rights?.control == true && model.rights?.unlock == true)
        #expect(model.surface?.name == "Display 1")
        #expect(pageSent.all.isEmpty, "the demo page posted \(pageSent.all)")
        #expect(backend.calls.isEmpty, "the demo desktop called \(backend.calls)")
        await model.stop()
    }

    /// The window's own factory: a demo directory builds a demo desktop, a live one an own-account desktop.
    @Test func workspaceFactoryPicksDemoMode() throws {
        let host = try MacHost(DemoMac.studio)
        #expect(WorkspaceModel.makeDesktopModel(host: host, directory: .demo()).desktopMode == .demo)
    }
}
