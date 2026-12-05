import Foundation
import OSLog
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

    private static func event(_ e: String, _ d: String) -> String { #"{"v":1,"t":"event","e":"\#(e)","d":\#(d)}"# }

    /// A demo model fed the demo page's opening events, with every post recorded; no web view.
    private func streamingDemo() async throws -> (DesktopSessionModel, Posted, Posted) {
        let model = try demoModel(SpyBackend())
        let posted = Posted()
        model.post = { posted.append($0) }
        let written = Posted()
        model.writePasteboard = { written.append($0) }
        _ = await model.handle(Self.event("status", #"{"s":"streaming"}"#))
        _ = await model.handle(Self.event("rights", #"{"control":true,"clipboard":true,"surface":true,"unlock":true,"audio":false}"#))
        return (model, posted, written)
    }

    @Test func unmuteShowsTheDemoSoundNote() async throws {
        let (model, posted, _) = try await streamingDemo()
        let before = posted.all.count
        model.toggleSound()
        #expect(model.toast?.text == "Sound isn't available in Demo Mode.")
        #expect(!model.soundOn)
        #expect(posted.all.count == before, "the demo unmute posted to the page")
    }

    @Test func clipboardShowsTheDemoNoteAndNeverTouchesThePasteboard() async throws {
        let (model, posted, written) = try await streamingDemo()
        let note = "Clipboard isn't connected in Demo Mode. With a real Mac, this moves text between this device and the Mac."
        let before = posted.all.count
        model.copyFromMac()
        #expect(model.toast?.text == note)
        #expect(model.toast?.seconds == 5)
        model.clearToast(model.toast?.id ?? 0)
        model.pasteToMac("from this device")
        #expect(model.toast?.text == note)
        #expect(model.clipTransfer == nil)
        #expect(posted.all.count == before, "a demo clipboard action posted to the page")
        #expect(written.all.isEmpty)
    }

    /// T-05-09: the demo unlock sends one demoUnlock with no payload; the password reaches no post and no log line.
    @Test func demoUnlockNeverSendsThePassword() async throws {
        let (model, posted, _) = try await streamingDemo()
        _ = await model.handle(Self.event("state", #"{"s":"locked","locked":true}"#))
        #expect(model.showingUnlock)
        #expect(model.unlockLine(at: .now).text == "Demo Mode accepts any password and doesn't send or save it.")
        let secret = "demo-secret-7f"
        let start = Date.now
        #expect(model.sendUnlock(secret))
        let demoUnlocks = posted.all.filter { $0.contains(#""c":"demoUnlock""#) }
        #expect(demoUnlocks.count == 1)
        #expect(!posted.all.contains { $0.contains(#""c":"unlock""#) })
        let leaked = posted.all.contains { $0.contains(secret) }
        #expect(!leaked, "a post carries the password")
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let logged = try store.getEntries(at: store.position(date: start)).contains { $0.composedMessage.contains(secret) }
        #expect(!logged, "a log line carries the password")

        // The page answers as demoClient does: unlocked by Portty, then the state flips; the Phase 3 toast shows.
        _ = await model.handle(Self.event("unlock", #"{"state":"unlocked","failures":0,"waitMs":0,"reason":"","byPortty":true}"#))
        _ = await model.handle(Self.event("state", #"{"s":"streaming","locked":false}"#))
        #expect(!model.isLocked)
        #expect(model.toast?.text == DesktopSessionModel.unlockedByPortty)
    }

    /// The own-account sheet keeps the Phase 3 help line.
    @Test func ownDesktopKeepsThePhase3HelpLine() async throws {
        let model = DesktopSessionModel(host: try MacHost("mac.example.invalid"), backend: SpyBackend())
        model.post = { _ in }
        _ = await model.handle(Self.event("status", #"{"s":"streaming"}"#))
        _ = await model.handle(Self.event("state", #"{"s":"locked","locked":true}"#))
        #expect(model.unlockLine(at: .now).text == UnlockPresentation.help)
    }

    /// The window's own factory: a demo directory builds a demo desktop, a live one an own-account desktop.
    @Test func workspaceFactoryPicksDemoMode() throws {
        let host = try MacHost(DemoMac.studio)
        #expect(WorkspaceModel.makeDesktopModel(host: host, directory: .demo()).desktopMode == .demo)
    }
}
