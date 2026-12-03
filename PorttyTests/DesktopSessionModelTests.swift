import Foundation
import PorttyKit
import SwiftUI
import Testing
@testable import Portty

/// The desktop model's lifecycle, driven by page events as JSON strings (no web view). The page owns reconnect; the
/// model only maps its events to the screen and sends wake, suspend and resume (CONTEXT D-07).
@MainActor
@Suite("DesktopSessionModelTests")
struct DesktopSessionModelTests {
    private static func model(
        desktop: [ScriptStep] = [], openFailures: [MacBackendError] = []
    ) throws -> (DesktopSessionModel, ScriptedMacBackend) {
        let backend = ScriptedMacBackend(script: MacScript(
            probe: MacProbe(sessions: [], desktopAlways: true), sessionCaps: [:], desktopCap: "SCRIPTED-DESKTOP-CAP-77ab",
            terminal: [], desktop: desktop, desktopOpenFailures: openFailures))
        return (DesktopSessionModel(host: try MacHost("mac.example.invalid"), backend: backend), backend)
    }

    private static func status(_ s: String) -> String { #"{"v":1,"t":"event","e":"status","d":{"s":"\#(s)"}}"# }
    private static func picture(_ on: Bool) -> String { #"{"v":1,"t":"event","e":"picture","d":{"on":\#(on)}}"# }

    private static func present(_ model: DesktopSessionModel) -> DesktopPresentation {
        .make(status: model.status, hasPicture: model.hasPicture, stillTrying: model.stillTrying,
              backOnline: model.backOnline, macName: "studio")
    }

    /// The commands the model sent to the page, by name.
    private static func commands(_ posted: [String]) -> [String] {
        posted.compactMap { json in
            let fields = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
            return fields?["t"] as? String == "cmd" ? fields?["c"] as? String : nil
        }
    }

    private func wait(_ timeout: Duration = .seconds(20), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    @Test func nativeNeverOpensWithoutPageRequest() async throws {
        let (model, backend) = try Self.model(desktop: [.close(code: 1006, reason: "")])
        var posted: [String] = []
        model.post = { posted.append($0) }

        _ = await model.handle(#"{"v":1,"t":"signal.open","n":1}"#)
        #expect(await wait { posted.contains { $0.contains(#""k":"close""#) } })
        #expect(backend.desktopOpenCount == 1)

        // A lost picture, wakes and a background round trip: none of them opens anything on its own.
        _ = await model.handle(Self.status("reconnecting"))
        model.wake(.network)
        model.wake(.foreground)
        model.scene(.background)
        model.scene(.active)
        try await Task.sleep(for: .seconds(1.5))
        #expect(backend.desktopOpenCount == 1)

        _ = await model.handle(#"{"v":1,"t":"signal.open","n":2}"#)
        #expect(await wait { backend.desktopOpenCount == 2 })
        await model.stop()
    }

    @Test func pictureLostShowsReconnectingThenBackOnline() async throws {
        let (model, _) = try Self.model()
        _ = await model.handle(Self.status("streaming"))
        _ = await model.handle(Self.picture(true))
        #expect(Self.present(model).statusWord == "Live")
        #expect(Self.present(model).banner == nil)

        _ = await model.handle(Self.picture(false))
        _ = await model.handle(Self.status("reconnecting"))
        #expect(model.status == .reconnecting)
        #expect(model.reconnectingSince != nil)
        #expect(Self.present(model).statusWord == "Reconnecting...")
        #expect(Self.present(model).banner == DesktopPresentation.reconnecting)
        // The last frame stays up: no Connecting card while reconnecting.
        #expect(!Self.present(model).showsConnectingCard)

        model.stillTrying = true
        #expect(Self.present(model).banner == DesktopPresentation.stillTrying)

        _ = await model.handle(Self.status("streaming"))
        _ = await model.handle(Self.picture(true))
        #expect(model.backOnline)
        #expect(!model.stillTrying)
        #expect(model.reconnectingSince == nil)
        #expect(Self.present(model).banner == DesktopPresentation.backOnline)
        #expect(Self.present(model).statusWord == "Live")
    }

    @Test func firstStreamIsNotBackOnline() async throws {
        let (model, _) = try Self.model()
        _ = await model.handle(Self.status("streaming"))
        #expect(!model.backOnline)
    }

    @Test func backgroundThenActiveSendsSuspendThenResumeOnce() async throws {
        let (model, _) = try Self.model()
        var posted: [String] = []
        model.post = { posted.append($0) }
        _ = await model.handle(Self.status("streaming"))
        _ = await model.handle(Self.picture(true))

        model.scene(.inactive)
        model.scene(.background)
        #expect(model.status == .connecting)
        #expect(!model.hasPicture)
        #expect(Self.present(model).showsConnectingCard)
        #expect(Self.present(model).connectingText == "Connecting to studio...")
        model.scene(.background)
        model.scene(.inactive)
        model.scene(.active)
        #expect(Self.commands(posted) == ["suspend", "resume"])
    }

    @Test func inactiveSendsNothing() async throws {
        let (model, _) = try Self.model()
        var posted: [String] = []
        model.post = { posted.append($0) }
        model.scene(.inactive)
        #expect(posted.isEmpty)
    }

    @Test func foregroundAndNetworkSendWakeExternal() async throws {
        let (model, _) = try Self.model()
        var posted: [String] = []
        model.post = { posted.append($0) }
        model.scene(.active)
        model.wake(.network)
        #expect(posted == Array(repeating: #"{"c":"wake","reason":"external","t":"cmd","v":1}"#, count: 2))
    }

    @Test func finalStateIsNotResumedFromBackground() async throws {
        let (model, _) = try Self.model()
        var posted: [String] = []
        model.post = { posted.append($0) }
        _ = await model.handle(Self.status("desktop_off"))
        model.scene(.background)
        model.scene(.active)
        #expect(!Self.commands(posted).contains("resume"))
        #expect(model.status == .final(.desktopOff))
    }

    @Test func crashShowsReconnecting() async throws {
        let (model, _) = try Self.model()
        _ = await model.handle(Self.status("streaming"))
        _ = await model.handle(Self.picture(true))
        model.contentProcessTerminated()
        #expect(model.status == .reconnecting)
        #expect(!model.hasPicture)
        #expect(Self.present(model).banner == DesktopPresentation.reconnecting)
    }

    @Test func refusedPlayStillGetsPlayCommand() async throws {
        let (model, _) = try Self.model()
        var posted: [String] = []
        model.post = { posted.append($0) }
        _ = await model.handle(#"{"v":1,"t":"event","e":"needsPlay","d":{}}"#)
        _ = await model.handle(#"{"v":1,"t":"event","e":"quality","d":{"slow":true}}"#)
        #expect(posted == [#"{"c":"play","t":"cmd","v":1}"#])
    }

    /// The page's side of a failed open: the relay reports the close, then the page asks check (desktopClient classify).
    private func openAndFail(_ model: DesktopSessionModel, n: Int, posted: () -> [String]) async -> String? {
        _ = await model.handle(#"{"v":1,"t":"signal.open","n":\#(n)}"#)
        _ = await wait { posted().contains { $0.contains(#""k":"close""#) && $0.contains(#""n":\#(n)"#) } }
        return await model.handle(#"{"v":1,"t":"check"}"#)
    }

    @Test func refusedTwiceEndsInCouldntOpenAndStopsRedialling() async throws {
        let refused = MacBackendError.handshakeRefused(status: 401, porttyMarker: false)
        let (model, backend) = try Self.model(openFailures: [refused, refused])
        var posted: [String] = []
        model.post = { posted.append($0) }

        // One page open: the relay's own re-mint makes it two Mac opens, both refused.
        #expect(await openAndFail(model, n: 1) { posted } == "token")
        #expect(backend.desktopOpenCount == 2)
        let final = try #require(Self.present(model).finalContent)
        #expect(final.title == "Couldn't open this desktop")
        #expect(final.body == "The Mac didn't accept this device. Try again. If it keeps happening, quit and reopen Portty on the Mac.")
        #expect(final.primary == .tryAgain)
        #expect(final.secondary == .backToMacs)
        #expect(final.primary.title == "Try Again")
        #expect(final.secondary?.title == "Back to Macs")
        #expect(await model.handle(#"{"v":1,"t":"beforeRedial"}"#) == "stop")
        #expect(Self.commands(posted) == ["suspend"])
        // A late status from the stopped client does not leave the final state.
        _ = await model.handle(Self.status("reconnecting"))
        #expect(Self.present(model).finalContent == final)

        model.tryAgain()
        #expect(model.status == .connecting)
        #expect(Self.present(model).finalContent == nil)
        #expect(Self.commands(posted) == ["suspend", "resume"])
        #expect(await model.handle(#"{"v":1,"t":"beforeRedial"}"#) == "go")
        #expect(backend.desktopOpenCount == 2)

        // The fresh page client opens once; the Mac now accepts it.
        _ = await model.handle(#"{"v":1,"t":"signal.open","n":2}"#)
        #expect(await wait { posted.contains { $0.contains(#""k":"opened""#) } })
        #expect(backend.desktopOpenCount == 3)
        model.tryAgain()
        #expect(Self.commands(posted) == ["suspend", "resume"])
        await model.stop()
    }

    @Test func statusLineMatchesUISpec() {
        func word(_ status: DesktopSessionModel.Status, picture: Bool = false) -> String {
            DesktopPresentation.make(status: status, hasPicture: picture, stillTrying: false, backOnline: false, macName: "m")
                .statusWord
        }
        #expect(word(.connecting) == "Connecting...")
        #expect(word(.live) == "Connecting...")
        #expect(word(.live, picture: true) == "Live")
        #expect(word(.reconnecting) == "Reconnecting...")
        #expect(word(.unreachable) == "Can't reach")
        #expect(DesktopPresentation.reconnecting.body == "The picture comes back when the Mac answers.")
        #expect(DesktopPresentation.stillTrying.title == "Still trying.")
        #expect(DesktopPresentation.stillTrying.body == "Check that Tailscale is on and the Mac is awake.")
    }
}
