import Foundation
import PorttyKit
import Testing
@testable import Portty

/// The desktop chrome's state, driven by scripted page events as JSON strings (no web view).
@MainActor
@Suite("DesktopChromeTests")
struct DesktopChromeTests {
    private static func model() throws -> (DesktopSessionModel, Posted) {
        let backend = ScriptedMacBackend(script: MacScript(
            probe: MacProbe(sessions: [], desktopAlways: true), sessionCaps: [:], desktopCap: "SCRIPTED-DESKTOP-CAP-77ab",
            terminal: [], desktop: [], desktopOpenFailures: []))
        let model = DesktopSessionModel(host: try MacHost("mac.example.invalid"), backend: backend)
        let posted = Posted()
        model.post = { posted.all.append($0) }
        return (model, posted)
    }

    /// Everything the model sent to the page.
    final class Posted {
        var all: [String] = []
        var commands: [String] {
            all.compactMap { json in
                let fields = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
                return fields?["t"] as? String == "cmd" ? fields?["c"] as? String : nil
            }
        }
    }

    private static func event(_ e: String, _ d: String) -> String { #"{"v":1,"t":"event","e":"\#(e)","d":\#(d)}"# }
    private static func status(_ s: String) -> String { event("status", #"{"s":"\#(s)"}"#) }
    private static func picture(_ on: Bool) -> String { event("picture", #"{"on":\#(on)}"#) }
    private static func sound(on: Bool = false, refused: Bool = false, unavailable: Bool = false) -> String {
        event("sound", #"{"on":\#(on),"refused":\#(refused),"unavailable":\#(unavailable)}"#)
    }
    private static func rights(control: Bool = true, clipboard: Bool = true, surface: Bool = true, audio: Bool = true) -> String {
        event("rights", #"{"control":\#(control),"clipboard":\#(clipboard),"surface":\#(surface),"unlock":false,"audio":\#(audio)}"#)
    }

    /// Hello, then streaming and the first picture.
    private static func live(_ model: DesktopSessionModel, rights: String = rights()) async {
        _ = await model.handle(rights)
        _ = await model.handle(status("streaming"))
        _ = await model.handle(picture(true))
    }

    @Test func soundOnThenReconnectingShowsMutedAgain() async throws {
        let (model, posted) = try Self.model()
        await Self.live(model)
        #expect(!model.soundOn)
        #expect(DesktopToolbar.soundGlyph(on: model.soundOn) == ("speaker.slash.fill", "Unmute"))

        model.toggleSound()
        #expect(posted.commands.last == "unmute")
        _ = await model.handle(Self.sound(on: true))
        #expect(model.soundOn)
        #expect(DesktopToolbar.soundGlyph(on: model.soundOn) == ("speaker.wave.2.fill", "Mute"))
        model.toggleSound()
        #expect(posted.commands.last == "mute")

        // The glyph goes back to muted the moment the connection drops, before the page's own sound off arrives.
        _ = await model.handle(Self.status("reconnecting"))
        #expect(!model.soundOn)
        #expect(DesktopToolbar.soundGlyph(on: model.soundOn).label == "Unmute")
        // A late sound on from a play that settled after the drop cannot turn it back on.
        _ = await model.handle(Self.sound(on: true))
        #expect(!model.soundOn)
    }

    @Test func backgroundReturnStartsMuted() async throws {
        let (model, _) = try Self.model()
        await Self.live(model)
        _ = await model.handle(Self.sound(on: true))
        model.scene(.background)
        #expect(!model.soundOn)
        model.scene(.active)
        _ = await model.handle(Self.status("streaming"))
        #expect(!model.soundOn)
    }

    @Test func soundHintShowsOncePerVisitOnTheFirstPicture() async throws {
        let (model, _) = try Self.model()
        await Self.live(model)
        #expect(model.toast?.text == "Sound is off. Tap Unmute to hear this Mac.")
        #expect(model.toast?.seconds == 3)
        let first = try #require(model.toast)
        model.clearToast(first.id)

        // A reconnect and a new picture in the same visit: no second hint.
        _ = await model.handle(Self.picture(false))
        _ = await model.handle(Self.status("reconnecting"))
        _ = await model.handle(Self.status("streaming"))
        _ = await model.handle(Self.picture(true))
        #expect(model.toast == nil)

        // A new visit is a new model.
        let (next, _) = try Self.model()
        await Self.live(next)
        #expect(next.toast?.text == "Sound is off. Tap Unmute to hear this Mac.")
    }

    @Test func noSoundHintWhenTheMacOffersNoSound() async throws {
        let (model, _) = try Self.model()
        await Self.live(model, rights: Self.rights(audio: false))
        #expect(model.toast == nil)
    }

    @Test func unmutingHidesTheHint() async throws {
        let (model, _) = try Self.model()
        await Self.live(model)
        _ = await model.handle(Self.sound(on: true))
        #expect(model.toast == nil)
    }

    @Test func refusedAndUnavailableShowTheirToasts() async throws {
        let (model, _) = try Self.model()
        await Self.live(model)
        _ = await model.handle(Self.sound(refused: true))
        #expect(model.toast?.text == "Couldn't turn sound on. Tap Unmute to try again.")
        #expect(!model.soundOn)
        _ = await model.handle(Self.sound(unavailable: true))
        #expect(model.toast?.text == "Sound isn't available from this Mac right now.")
        #expect(model.toast?.seconds == 1.5)
    }

    // MARK: View Only and Control, Show menu

    /// The mode commands the model sent, in order.
    private static func modes(_ posted: Posted) -> [String] {
        posted.all.compactMap { json in
            let fields = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
            return fields?["c"] as? String == "mode" ? fields?["mode"] as? String : nil
        }
    }

    private static func surface(_ kind: String, _ id: Int, _ name: String, reason: String = "") -> String {
        event("surface", #"{"kind":"\#(kind)","id":\#(id),"name":"\#(name)","reason":"\#(reason)"}"#)
    }

    private static let list = event(
        "surfaces", #"{"displays":[{"id":1,"name":"Main Display"},{"id":2,"name":"Display 2"}],"windows":[]}"#)

    @Test func withoutTheControlRightViewOnlyIsForcedAndControlIsDisabled() async throws {
        let (model, posted) = try Self.model()
        await Self.live(model, rights: Self.rights(control: false))
        #expect(model.mode == .view)
        #expect(Self.modes(posted) == ["view"])
        #expect(DesktopToolbar.controlReason(model) == "This Mac allows viewing only")
        model.setMode(.control)
        #expect(model.mode == .view)
        #expect(Self.modes(posted) == ["view"])
        #expect(DesktopChromeTests.word(model) == "Live · View Only")
    }

    @Test func controlIsTheDefaultAndTheChoiceIsNotRemembered() async throws {
        let (model, posted) = try Self.model()
        await Self.live(model)
        #expect(model.mode == .control)
        #expect(DesktopToolbar.controlReason(model) == nil)
        #expect(Self.modes(posted) == ["control"])
        #expect(DesktopChromeTests.word(model) == "Live")

        model.setMode(.view)
        #expect(model.mode == .view)
        #expect(Self.modes(posted) == ["control", "view"])

        // An in-page reconnect is the same visit and connection choice: the next hello keeps View Only.
        _ = await model.handle(Self.status("reconnecting"))
        await Self.live(model)
        #expect(model.mode == .view)

        // A new connection (back from background) starts at the default again.
        model.scene(.background)
        model.scene(.active)
        await Self.live(model)
        #expect(model.mode == .control)
        #expect(Self.modes(posted).last == "control")
    }

    @Test func viewOnlyBlockedInputShowsItsToast() async throws {
        let (model, _) = try Self.model()
        await Self.live(model)
        _ = await model.handle(Self.event("inputBlocked", #"{"reason":"viewOnly"}"#))
        #expect(model.toast?.text == "View Only. Switch to Control in Desktop Options to click and type.")
    }

    @Test func showMenuIsHiddenWithoutTheSurfaceRight() async throws {
        let (model, _) = try Self.model()
        await Self.live(model, rights: Self.rights(surface: false))
        #expect(model.availability(.picker).hidden)
        let (granted, _) = try Self.model()
        await Self.live(granted)
        #expect(!granted.availability(.picker).hidden)
        #expect(!granted.availability(.picker).disabled)
    }

    @Test func showMenuLoadsThenListsOrFails() async throws {
        let (model, posted) = try Self.model()
        await Self.live(model)
        model.requestSurfaces()
        #expect(model.surfaceList == .loading)
        #expect(posted.commands.last == "surfaces")
        _ = await model.handle(Self.list)
        #expect(model.surfaceList == .ready(DesktopSurfaceList(
            displays: [.init(id: 1, name: "Main Display"), .init(id: 2, name: "Display 2")], windows: [])))

        // Each opening asks again and shows Loading... until the answer.
        model.requestSurfaces()
        #expect(model.surfaceList == .loading)
        _ = await model.handle(Self.event("surfacesFailed", "{}"))
        #expect(model.surfaceList == .failed)
    }

    @Test func pickingASurfaceKeepsThePreviousOneUntilTheMacConfirms() async throws {
        let (model, posted) = try Self.model()
        await Self.live(model)
        _ = await model.handle(Self.surface("display", 1, "Main Display"))
        #expect(model.toast?.text != "Showing the main display")

        model.select(.window, id: 4242, name: "Terminal")
        #expect(posted.all.last?.contains(#""c":"select""#) == true)
        #expect(posted.all.last?.contains(#""kind":"window""#) == true)
        #expect(posted.all.last?.contains(#""id":4242"#) == true)
        #expect(model.surface?.id == 1)
        #expect(model.availability(.picker).reason == "Switching...")
        // One pick at a time.
        let sent = posted.all.count
        model.select(.display, id: 2, name: "Display 2")
        #expect(posted.all.count == sent)

        _ = await model.handle(Self.surface("window", 4242, "Terminal"))
        #expect(model.surface?.id == 4242)
        #expect(!model.availability(.picker).disabled)
        #expect(model.toast?.text == "Showing Terminal")

        model.select(.display, id: 1, name: "Main Display")
        _ = await model.handle(Self.surface("display", 1, "Main Display"))
        #expect(model.toast?.text == "Showing the main display")
    }

    @Test func aRefusedOrUnansweredPickKeepsThePreviousSurface() async throws {
        let (model, _) = try Self.model()
        model.switchTimeout = .milliseconds(50)
        await Self.live(model)
        _ = await model.handle(Self.surface("display", 1, "Main Display"))

        model.select(.window, id: 4242, name: "Terminal")
        _ = await model.handle(Self.event("selectFailed", "{}"))
        #expect(model.toast?.text == "Couldn't switch to Terminal. Still showing Main Display.")
        #expect(model.toast?.seconds == 5)
        #expect(model.surface?.id == 1)
        #expect(!model.availability(.picker).disabled)

        model.select(.display, id: 2, name: "Display 2")
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.toast?.text == "Couldn't switch to Display 2. Still showing Main Display.")
        #expect(!model.availability(.picker).disabled)
    }

    @Test func aWindowOrDisplayThatGoesAwaySaysSo() async throws {
        let (model, _) = try Self.model()
        await Self.live(model)
        _ = await model.handle(Self.surface("window", 4242, "Terminal"))
        _ = await model.handle(Self.surface("display", 1, "Main Display", reason: "window_closed"))
        #expect(model.toast?.text == "The shared window closed. Showing the main display.")
        #expect(model.toast?.seconds == 5)
        _ = await model.handle(Self.surface("display", 1, "Main Display", reason: "display_gone"))
        #expect(model.toast?.text == "The shared display disconnected. Showing the main display.")
    }

    @Test func showLabelFallsBackWhenThereIsNoName() async throws {
        let (model, _) = try Self.model()
        #expect(model.showLabel == "Shared screen")
        await Self.live(model)
        _ = await model.handle(Self.surface("window", 7, "\\u0007"))
        #expect(model.showLabel == "Shared screen")
        _ = await model.handle(Self.surface("window", 8, "Notes"))
        #expect(model.showLabel == "Notes")
        model.select(.display, id: 1, name: "Main Display")
        #expect(model.showLabel == "Switching...")
    }

    private static func word(_ model: DesktopSessionModel) -> String {
        DesktopPresentation.make(
            status: model.status, hasPicture: model.hasPicture, stillTrying: false, backOnline: false, macName: "studio",
            viewOnly: model.mode == .view).statusWord
    }
}
