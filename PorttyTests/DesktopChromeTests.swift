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
}
