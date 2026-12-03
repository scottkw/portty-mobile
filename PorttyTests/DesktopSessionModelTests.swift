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
        desktop: [ScriptStep] = [], openFailures: [MacBackendError] = [], mintDelays: [Duration] = []
    ) throws -> (DesktopSessionModel, ScriptedMacBackend) {
        let backend = ScriptedMacBackend(script: MacScript(
            probe: MacProbe(sessions: [], desktopAlways: true), sessionCaps: [:], desktopCap: "SCRIPTED-DESKTOP-CAP-77ab",
            terminal: [], desktop: desktop, desktopOpenFailures: openFailures, desktopMintDelays: mintDelays))
        return (DesktopSessionModel(host: try MacHost("mac.example.invalid"), backend: backend), backend)
    }

    private static func status(_ s: String) -> String { #"{"v":1,"t":"event","e":"status","d":{"s":"\#(s)"}}"# }
    private static func picture(_ on: Bool) -> String { #"{"v":1,"t":"event","e":"picture","d":{"on":\#(on)}}"# }

    private static func event(_ e: String, _ d: String) -> String { #"{"v":1,"t":"event","e":"\#(e)","d":\#(d)}"# }

    private static func present(_ model: DesktopSessionModel) -> DesktopPresentation {
        .make(status: model.status, hasPicture: model.hasPicture, stillTrying: model.stillTrying,
              backOnline: model.backOnline, macName: "studio", macState: model.macState, noPicture: model.noPicture,
              slow: model.slowConnection, heldAtMac: model.heldAtMac)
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

    private static func open(_ n: Int) -> String { #"{"v":1,"t":"signal.open","n":\#(n)}"# }
    private static let rights = #"{"v":1,"t":"event","e":"rights","d":{"control":true,"clipboard":true,"surface":true,"unlock":false,"audio":false}}"#
    private static func isOpened(_ text: String, _ n: Int) -> Bool { text.contains(#""k":"opened""#) && text.contains(#""n":\#(n)"#) }
    private static func isClose(_ text: String, _ n: Int, _ code: Int) -> Bool {
        text.contains(#""k":"close""#) && text.contains(#""n":\#(n)"#) && text.contains(#""code":\#(code)"#)
    }

    // MARK: Opens the screen did not ask for (WR-02, WR-03, WR-04)

    @Test func aReloadInTheBackgroundOrAFinalStateOpensNothing() async throws {
        let (model, backend) = try Self.model()
        var posted: [String] = []
        model.post = { posted.append($0) }
        model.scene(.background)
        _ = await model.handle(#"{"v":1,"t":"ready"}"#)
        #expect(Self.commands(posted).last == "suspend")
        _ = await model.handle(Self.open(1))
        try await Task.sleep(for: .milliseconds(300))
        #expect(backend.desktopOpenCount == 0)
        model.scene(.active)
        _ = await model.handle(Self.open(2))
        #expect(await wait { backend.desktopOpenCount == 1 })
        await model.stop()

        let (final, finalBackend) = try Self.model(desktop: [.close(code: 4410, reason: "")])
        final.post = { _ in }
        _ = await final.handle(Self.open(1))
        #expect(await wait { final.status == .final(.desktopOff) })
        final.contentProcessTerminated()
        _ = await final.handle(#"{"v":1,"t":"ready"}"#)
        _ = await final.handle(Self.open(2))
        try await Task.sleep(for: .milliseconds(300))
        #expect(finalBackend.desktopOpenCount == 1)
    }

    @Test func aStalledOpenDoesNotDelayTheNextPageOpen() async throws {
        let (model, backend) = try Self.model(mintDelays: [.seconds(30)])
        var posted: [String] = []
        model.post = { posted.append($0) }
        _ = await model.handle(Self.open(1))
        // The first open holds the slow mint before the second arrives (mint delays go by call order).
        #expect(await wait { backend.desktopMintCount == 1 })
        _ = await model.handle(Self.open(2))
        #expect(await wait(.seconds(2)) { posted.contains { Self.isOpened($0, 2) } })
        // A superseded open is silent.
        #expect(!posted.contains { $0.contains(#""k":"close""#) })
        await model.stop()
    }

    @Test func stopClosesEverythingAndNoLaterOpenReachesTheMac() async throws {
        let (model, backend) = try Self.model()
        var posted: [String] = []
        model.post = { posted.append($0) }
        _ = await model.handle(Self.open(1))
        #expect(await wait { posted.contains { Self.isOpened($0, 1) } })
        await model.stop()
        #expect(Self.commands(posted).last == "suspend")
        #expect(await wait { backend.desktopCloseCount == 1 })
        _ = await model.handle(Self.open(2))
        try await Task.sleep(for: .milliseconds(300))
        #expect(backend.desktopOpenCount == 1)
    }

    @Test func aQueuedOpenDoesNotRunAfterStop() async throws {
        let (model, backend) = try Self.model(mintDelays: [.seconds(1), .seconds(1)])
        var posted: [String] = []
        model.post = { posted.append($0) }
        _ = await model.handle(Self.open(1))
        _ = await model.handle(Self.open(2))
        await model.stop()
        try await Task.sleep(for: .seconds(1.5))
        #expect(!posted.contains { $0.contains(#""k":"opened""#) })
        #expect(backend.desktopOpenCount == 0)
    }

    @Test func restartAfterStopResumesTheSameVisit() async throws {
        let (model, backend) = try Self.model()
        var posted: [String] = []
        model.post = { posted.append($0) }
        _ = await model.handle(Self.rights)
        model.setMode(.view)
        await model.stop()
        model.restart()
        #expect(Self.commands(posted).suffix(2) == ["suspend", "resume"])
        #expect(model.status == .connecting)
        _ = await model.handle(Self.rights)
        #expect(model.mode == .view)
        _ = await model.handle(Self.open(1))
        #expect(await wait { backend.desktopOpenCount == 1 })
        await model.stop()
    }

    // MARK: Re-mint once on 4401 (CONTEXT D-06, WR-05)

    @Test func aTokenRejectedCloseRemintsOnceThenTheSecondIsFinal() async throws {
        let (model, backend) = try Self.model(desktop: [.close(code: 4401, reason: "token_invalid")])
        var posted: [String] = []
        model.post = { posted.append($0) }
        _ = await model.handle(Self.open(1))
        #expect(await wait { posted.contains { Self.isClose($0, 1, 1012) } })
        #expect(!posted.contains { $0.contains(#""code":4401"#) })
        #expect(model.status != .final(.refused))
        #expect(await model.handle(#"{"v":1,"t":"beforeRedial"}"#) == "go")
        // The page's redial: a fresh mint.
        _ = await model.handle(Self.open(2))
        #expect(await wait { model.status == .final(.refused) })
        #expect(posted.contains { Self.isClose($0, 2, 4401) })
        #expect(backend.desktopOpenCount == 2)
        #expect(Self.commands(posted).last == "suspend")
    }

    @Test func aHelloBetweenTwoTokenRejectedClosesAllowsAnotherRemint() async throws {
        let (model, _) = try Self.model(desktop: [.close(code: 4401, reason: "token_invalid")])
        var posted: [String] = []
        model.post = { posted.append($0) }
        _ = await model.handle(Self.open(1))
        #expect(await wait { posted.contains { Self.isClose($0, 1, 1012) } })
        _ = await model.handle(Self.rights)
        _ = await model.handle(Self.open(2))
        #expect(await wait { posted.contains { Self.isClose($0, 2, 1012) } })
        #expect(model.status != .final(.refused))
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
        // Off a final state Try Again is the Can't reach / No picture card's: a wake, never a second resume.
        model.tryAgain()
        #expect(Self.commands(posted) == ["suspend", "resume", "wake"])
        await model.stop()
    }

    @Test func fullMacClosesWithTooManyViewersAndStops() async throws {
        let (model, backend) = try Self.model(desktop: [.close(code: 4429, reason: "full")])
        var posted: [String] = []
        model.post = { posted.append($0) }

        _ = await model.handle(#"{"v":1,"t":"signal.open","n":1}"#)
        #expect(await wait { model.status == .final(.tooManyViewers) })
        let final = try #require(Self.present(model).finalContent)
        #expect(final.title == "Too many viewers")
        #expect(final.body == "studio's desktop already has as many viewers as it allows. Close it on another device, then try again.")
        #expect(final.primary == .tryAgain)
        #expect(final.secondary == .backToMacs)
        // The page asks check for a close before hello: it hears retry, and native stops the redial.
        #expect(await model.handle(#"{"v":1,"t":"check"}"#) == "retry")
        #expect(await model.handle(#"{"v":1,"t":"beforeRedial"}"#) == "stop")
        #expect(Self.commands(posted) == ["suspend"])

        model.tryAgain()
        #expect(model.status == .connecting)
        #expect(Self.commands(posted) == ["suspend", "resume"])
        #expect(backend.desktopOpenCount == 1)
        await model.stop()
    }

    @Test func tooManyViewersAtOpenIsFinal() async throws {
        let (model, _) = try Self.model(openFailures: [.handshakeRefused(status: 429, porttyMarker: false)])
        var posted: [String] = []
        model.post = { posted.append($0) }
        #expect(await openAndFail(model, n: 1) { posted } == "retry")
        #expect(model.status == .final(.tooManyViewers))
        #expect(Self.commands(posted) == ["suspend"])
    }

    @Test(arguments: [
        (MacBackendError.handshakeRefused(status: 410, porttyMarker: false), "off", DesktopFinalState.desktopOff),
        (.desktopOff, "off", .desktopOff),
        (.handshakeRefused(status: 403, porttyMarker: true), "other_account", .otherAccount),
    ])
    func openFailureAnswersCheck(error: MacBackendError, verdict: String, final: DesktopFinalState) async throws {
        let (model, _) = try Self.model(openFailures: [error])
        var posted: [String] = []
        model.post = { posted.append($0) }
        #expect(await openAndFail(model, n: 1) { posted } == verdict)
        #expect(model.status == .final(final))
    }

    @Test func networkFailureAnswersRetryAndStaysLive() async throws {
        let (model, _) = try Self.model(openFailures: [.unreachable(.timeout)])
        var posted: [String] = []
        model.post = { posted.append($0) }
        #expect(await openAndFail(model, n: 1) { posted } == "retry")
        #expect(model.status == .connecting)
        #expect(await model.handle(#"{"v":1,"t":"beforeRedial"}"#) == "go")
        #expect(Self.commands(posted).isEmpty)
    }

    @Test func everyFinalStateHasItsUISpecContent() {
        func content(_ final: DesktopFinalState) -> DesktopPresentation.FinalContent? {
            DesktopPresentation.make(status: .final(final), hasPicture: false, stillTrying: false, backOnline: false,
                                     macName: "studio").finalContent
        }
        let off = content(.desktopOff)
        #expect(off?.title == "Desktop turned off on studio")
        #expect(off?.body == "Turn on Always-available desktop in Portty on the Mac, under Settings, then Sharing, then open it again.")
        #expect(off?.icon == "display")
        #expect(off?.primary == .backToMacs)
        #expect(off?.secondary == nil)
        let account = content(.otherAccount)
        #expect(account?.title == "Different Tailscale account")
        #expect(account?.body == "This Mac only accepts devices signed in to the same Tailscale account. Sign in to the same account in the Tailscale app, then try again.")
        #expect(account?.icon == "person.crop.circle.badge.exclamationmark")
        #expect(account?.primary == .tryAgain)
        #expect(account?.secondary == .backToMacs)
        #expect(content(.tooManyViewers)?.icon == "person.3.fill")
        #expect(content(.refused)?.icon == "exclamationmark.triangle.fill")
    }

    @Test func pageFinalStatusesMapToFinalStates() async throws {
        for (kind, final) in [("token_rejected", DesktopFinalState.refused), ("desktop_off", .desktopOff),
                              ("other_account", .otherAccount)] {
            let (model, _) = try Self.model()
            _ = await model.handle(Self.status(kind))
            #expect(model.status == .final(final))
        }
    }

    @Test func macStatesShowTheirStageCards() async throws {
        let (model, _) = try Self.model()
        func state(_ s: String) async { _ = await model.handle(#"{"v":1,"t":"event","e":"state","d":{"s":"\#(s)"}}"#) }
        _ = await model.handle(Self.status("streaming"))

        await state("display_asleep")
        let asleep = try #require(Self.present(model).stageCard)
        #expect(asleep.title == "Display asleep")
        #expect(asleep.body == "The Mac's display is off. The picture comes back when it wakes.")
        #expect(asleep.icon == "moon.fill")
        #expect(!Self.present(model).showsConnectingCard)

        await state("needs_permission")
        #expect(Self.present(model).stageCard?.title == "Needs permission on the Mac")
        await state("awaiting_approval")
        #expect(Self.present(model).stageCard?.title == "Waiting for approval at the Mac")
        await state("capture_paused")
        #expect(Self.present(model).stageCard?.title == "Desktop paused")
        #expect(Self.present(model).stageCard?.body == "Portty stopped showing this Mac's screen after repeated errors. On the Mac, open Portty, go to Settings, then Sharing, and run Test Capture.")

        await state("streaming")
        #expect(Self.present(model).stageCard == nil)
        await state("locked")
        #expect(Self.present(model).stageCard == nil)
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

    // MARK: Slow and blocked connections (DESK-11)

    @Test func slowBannerHidesOnRecoveryAndADismissHoldsUntilTheNextEpisode() async throws {
        let (model, _) = try Self.model()
        func quality(_ slow: Bool) async { _ = await model.handle(Self.event("quality", #"{"slow":\#(slow)}"#)) }
        _ = await model.handle(Self.status("streaming"))
        _ = await model.handle(Self.picture(true))

        await quality(true)
        #expect(Self.present(model).notices == [.slowConnection])
        await quality(false)
        #expect(Self.present(model).notices.isEmpty)

        await quality(true)
        model.dismissSlow()
        #expect(Self.present(model).notices.isEmpty)
        // Still the same slow episode: the dismiss holds.
        await quality(true)
        #expect(Self.present(model).notices.isEmpty)
        // A recovery, then a new slow episode, shows it again.
        await quality(false)
        await quality(true)
        #expect(Self.present(model).notices == [.slowConnection])
        // The banner never covers the picture with a card.
        #expect(Self.present(model).stageCard == nil)
    }

    @Test func blockedMediaPathShowsNoPictureUntilAPictureArrives() async throws {
        let (model, _) = try Self.model()
        var posted: [String] = []
        model.post = { posted.append($0) }
        _ = await model.handle(Self.event("localNetwork", #"{"blocked":true}"#))

        let card = try #require(Self.present(model).stageCard)
        #expect(card.title == "No picture from studio")
        #expect(card.body == "Portty reached the Mac, but the picture can't get through. Check each of these, then try again:")
        #expect(card.steps == [
            "1. Tailscale is connected on this device.",
            "2. Local Network is on for Portty: Settings > Privacy & Security > Local Network.",
            "3. Your tailnet allows UDP port 7444 between this device and the Mac.",
            "4. The Mac's firewall allows Portty.",
        ])
        #expect(card.actions == [.tryAgain, .openSettings])
        #expect(card.icon == "exclamationmark.triangle.fill")
        #expect(!Self.present(model).showsConnectingCard)

        model.tryAgain()
        #expect(Self.commands(posted) == ["wake"])
        #expect(posted.last?.contains(#""reason":"external""#) == true)

        _ = await model.handle(Self.status("streaming"))
        _ = await model.handle(Self.picture(true))
        #expect(Self.present(model).stageCard == nil)
        // The blocked watcher never clears itself: a later lost picture is Reconnecting, not No picture.
        _ = await model.handle(Self.picture(false))
        #expect(Self.present(model).stageCard == nil)
    }

    @Test func unreachableWithSignallingDownShowsCantReach() async throws {
        let (model, _) = try Self.model(openFailures: [.unreachable(.timeout)])
        var posted: [String] = []
        model.post = { posted.append($0) }
        _ = await model.handle(#"{"v":1,"t":"signal.open","n":1}"#)
        #expect(await wait { posted.contains { $0.contains(#""k":"close""#) } })
        _ = await model.handle(Self.status("reconnecting"))
        _ = await model.handle(Self.status("unreachable"))

        let card = try #require(Self.present(model).stageCard)
        #expect(card.title == "Can't reach studio")
        #expect(card.body == "Check that it's awake and Tailscale is on. Portty keeps trying.")
        #expect(card.icon == "wifi.exclamationmark")
        #expect(card.actions == [.tryAgain])
        // The card replaces the banner.
        #expect(Self.present(model).banner == nil)
        #expect(Self.present(model).statusWord == "Can't reach")

        posted.removeAll()
        model.tryAgain()
        #expect(Self.commands(posted) == ["wake"])
        await model.stop()
    }

    @Test func unreachableAfterTheMacAnsweredShowsNoPicture() async throws {
        let (model, _) = try Self.model()
        _ = await model.handle(#"{"v":1,"t":"signal.open","n":1}"#)
        #expect(await wait { model.macAnswered })
        _ = await model.handle(Self.status("unreachable"))
        #expect(Self.present(model).stageCard?.title == "No picture from studio")
        #expect(Self.present(model).stageCard?.actions == [.tryAgain, .openSettings])
        await model.stop()
    }

    @Test func bannersStackAtMostTwoAndReconnectingHidesTheOthers() async throws {
        let (model, _) = try Self.model()
        _ = await model.handle(Self.status("streaming"))
        _ = await model.handle(Self.picture(true))
        _ = await model.handle(Self.event("quality", #"{"slow":true}"#))
        _ = await model.handle(Self.event("control", #"{"heldAtMac":true}"#))
        #expect(Self.present(model).banner == nil)
        #expect(Self.present(model).notices == [.slowConnection, .someoneUsing])

        _ = await model.handle(Self.picture(false))
        _ = await model.handle(Self.status("reconnecting"))
        #expect(Self.present(model).banner == DesktopPresentation.reconnecting)
        #expect(Self.present(model).notices.isEmpty)

        // Back online plus both notices: two banners in all, in stacking order.
        _ = await model.handle(Self.status("streaming"))
        _ = await model.handle(Self.picture(true))
        #expect(Self.present(model).banner == DesktopPresentation.backOnline)
        #expect(Self.present(model).notices == [.slowConnection])

        model.backOnline = false
        _ = await model.handle(Self.event("control", #"{"heldAtMac":false}"#))
        #expect(Self.present(model).notices == [.slowConnection])
    }
}
