import Foundation
import PorttyKit
import Synchronization
import Testing
@testable import Portty

/// What the fake Mac received, across the script's thread.
private final class Received: Sendable {
    private let store = Mutex<[String]>([])
    var all: [String] { store.withLock { $0 } }
    func append(_ text: String) { store.withLock { $0.append(text) } }
}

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

    /// View Only lasts the whole visit to the screen: app switches, web-content reloads and Try Again keep it (WR-01).
    @Test func viewOnlyLastsTheWholeVisit() async throws {
        let (model, posted) = try Self.model()
        await Self.live(model)
        #expect(model.mode == .control)
        #expect(DesktopToolbar.controlReason(model) == nil)
        #expect(Self.modes(posted) == ["control"])
        #expect(DesktopChromeTests.word(model) == "Live")

        model.setMode(.view)
        #expect(model.mode == .view)
        #expect(Self.modes(posted) == ["control", "view"])

        // An in-page reconnect: the next hello keeps View Only.
        _ = await model.handle(Self.status("reconnecting"))
        await Self.live(model)
        #expect(model.mode == .view)

        // App switch
        model.scene(.background)
        model.scene(.active)
        await Self.live(model)
        #expect(model.mode == .view)
        #expect(Self.modes(posted).last == "view")

        // Web-content reload
        model.contentProcessTerminated()
        await Self.live(model)
        #expect(model.mode == .view)

        // Final state, then Try Again
        _ = await model.handle(Self.status("desktop_off"))
        model.tryAgain()
        await Self.live(model)
        #expect(model.mode == .view)
        #expect(!Self.modes(posted).dropFirst(1).contains("control"))

        // Only the user changes it back.
        model.setMode(.control)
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

    // MARK: Clipboard

    private static func clip(_ op: String, _ outcome: String, text: String? = nil) -> String {
        guard let text else { return event("clip", #"{"op":"\#(op)","outcome":"\#(outcome)"}"#) }
        return event("clip", #"{"op":"\#(op)","outcome":"\#(outcome)","text":"\#(text)"}"#)
    }

    private func wait(_ timeout: Duration = .seconds(20), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    @Test func copyFromMacWritesTheTextLocallyAndSaysSo() async throws {
        let (model, posted) = try Self.model()
        var written: [String] = []
        model.writePasteboard = { written.append($0) }
        await Self.live(model)

        model.copyFromMac()
        #expect(posted.commands.last == "copyFromMac")
        #expect(model.clipTransfer == .copy)
        // Both buttons stay disabled until the outcome: a second tap sends nothing.
        model.copyFromMac()
        #expect(posted.commands.filter { $0 == "copyFromMac" }.count == 1)
        #expect(written.isEmpty)

        _ = await model.handle(Self.clip("copy", "copied", text: "from the Mac"))
        #expect(written == ["from the Mac"])
        #expect(model.clipTransfer == nil)
        #expect(model.toast?.text == "Copied from Mac")
        #expect(model.toast?.seconds == 3)
    }

    @Test(arguments: [
        ("empty", "The Mac's clipboard has no text", 3.0),
        ("hidden", "The Mac's clipboard holds a hidden item, such as a password. It wasn't copied.", 5.0),
        ("approval", "Waiting for approval at the Mac. macOS is asking before Portty reads its clipboard.", 5.0),
        ("tooLarge", "The Mac's clipboard text is too large to copy (limit 1 MB).", 5.0),
        ("failed", "Couldn't copy from the Mac. Try again.", 5.0),
    ])
    func eachCopyOutcomeHasItsToast(outcome: String, text: String, seconds: Double) async throws {
        let (model, _) = try Self.model()
        var written: [String] = []
        model.writePasteboard = { written.append($0) }
        await Self.live(model)
        model.copyFromMac()
        _ = await model.handle(Self.clip("copy", outcome))
        #expect(model.toast?.text == text)
        #expect(model.toast?.seconds == seconds)
        #expect(model.clipTransfer == nil)
        #expect(written.isEmpty)
    }

    @Test func aSlowCopyShowsProgressUntilTheOutcome() async throws {
        let (model, _) = try Self.model()
        model.clipSlowAfter = .milliseconds(10)
        await Self.live(model)
        model.copyFromMac()
        #expect(await wait { model.toast?.text == "Copying from the Mac..." })
        #expect(model.toast?.seconds == .infinity)
        _ = await model.handle(Self.clip("copy", "failed"))
        #expect(model.toast?.text == "Couldn't copy from the Mac. Try again.")

        // A fast one never shows the progress toast.
        let (fast, _) = try Self.model()
        fast.clipSlowAfter = .milliseconds(200)
        await Self.live(fast)
        fast.copyFromMac()
        _ = await fast.handle(Self.clip("copy", "empty"))
        try await Task.sleep(for: .milliseconds(300))
        #expect(fast.toast?.text == "The Mac's clipboard has no text")
    }

    @Test func clipboardIsHiddenWithoutTheClipboardRight() async throws {
        let (model, posted) = try Self.model()
        await Self.live(model, rights: Self.rights(clipboard: false))
        #expect(model.availability(.clipboard).hidden)
        model.copyFromMac()
        #expect(!posted.commands.contains("copyFromMac"))
        #expect(model.clipTransfer == nil)
    }

    @Test func aLateCopyOutcomeAfterAResetWritesNothing() async throws {
        let (model, _) = try Self.model()
        var written: [String] = []
        model.writePasteboard = { written.append($0) }
        model.clipSlowAfter = .milliseconds(10)
        await Self.live(model)
        model.copyFromMac()
        #expect(await wait { model.toast?.text == "Copying from the Mac..." })
        model.scene(.background)
        #expect(model.clipTransfer == nil)
        #expect(model.toast == nil)
        _ = await model.handle(Self.clip("copy", "copied", text: "late"))
        #expect(written.isEmpty)
        #expect(model.toast == nil)
    }

    /// The real page in the web view against a fake Mac: Copy from Mac sends clip_get, the Mac answers with its text in
    /// one chunk, and the text reaches the pasteboard writer.
    @Test func scriptedCopyFromMacPutsTheMacsTextOnTheDevice() async throws {
        let text = "Hello from the Mac \u{2014} \u{2713}"
        let received = Received()
        let data = try JSONSerialization.data(withJSONObject: [
            "type": "clip_data", "xid": "x1", "seq": 0, "total": 1, "len": text.utf8.count, "text": text,
        ])
        let script = MacScript(
            probe: MacProbe(sessions: [], desktopAlways: true), sessionCaps: [:], desktopCap: "SCRIPTED-DESKTOP-CAP-c11b",
            terminal: [],
            desktop: [
                .expectClient("hello", { DesktopSliceTests.frameType($0) == "hello" }),
                .server(.text(try DesktopSliceTests.fixtureFrame("hello-server"))),
                .expectClient("offer", { message in
                    received.append("offer")
                    return DesktopSliceTests.frameType(message) == "offer"
                }),
                .expectClient("clip_get", { message in
                    guard case .text(let frame) = message else { return false }
                    received.append(frame)
                    return DesktopSliceTests.frameType(message) == "clip_get"
                }),
                .server(.text(String(decoding: data, as: UTF8.self))),
                .server(.text(#"{"type":"clip_result","xid":"x1","outcome":"ok"}"#)),
            ])
        let model = DesktopSessionModel(host: try MacHost("mac.example.invalid"), backend: ScriptedMacBackend(script: script))
        var written: [String] = []
        model.writePasteboard = { written.append($0) }
        let host = ViewerWebHost(model: model)
        let window = try DesktopSliceTests.show(host)
        defer {
            host.tearDown()
            window.isHidden = true
        }

        #expect(await wait { model.rights?.clipboard == true && received.all == ["offer"] })
        #expect(written.isEmpty)
        model.copyFromMac()
        #expect(await wait { !written.isEmpty })
        #expect(written == [text])
        #expect(received.all.last == #"{"type":"clip_get","xid":"x1"}"#)
        #expect(model.toast?.text == "Copied from Mac")
        await model.stop()
    }

    /// The paste commands the model sent: each one's text.
    private static func pastes(_ posted: Posted) -> [String] {
        posted.all.compactMap { json in
            let fields = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
            return fields?["c"] as? String == "pasteToMac" ? fields?["text"] as? String : nil
        }
    }

    @Test func pasteToMacSendsTheTextAndSaysSo() async throws {
        let (model, posted) = try Self.model()
        await Self.live(model)
        #expect(model.mode == .control)
        model.pasteToMac("to the \"Mac\"\n")
        #expect(Self.pastes(posted) == ["to the \"Mac\"\n"])
        #expect(model.clipTransfer == .paste)
        // One transfer at a time: neither a second paste nor a copy goes out meanwhile.
        model.pasteToMac("again")
        model.copyFromMac()
        #expect(Self.pastes(posted).count == 1)
        #expect(!posted.commands.contains("copyFromMac"))

        _ = await model.handle(Self.clip("paste", "sent"))
        #expect(model.clipTransfer == nil)
        #expect(model.toast?.text == "Sent to the Mac's clipboard. Tap Cmd, then type v to paste it there.")
        #expect(model.toast?.seconds == 5)
    }

    @Test func anEmptyOrTooLargeDeviceClipboardSendsNothing() async throws {
        let (model, posted) = try Self.model()
        await Self.live(model)
        model.pasteToMac("")
        #expect(model.toast?.text == "Your clipboard has no text")
        #expect(model.toast?.seconds == 3)
        model.pasteToMac(String(repeating: "a", count: (1 << 20) + 1))
        #expect(model.toast?.text == "Your clipboard text is too large to send (limit 1 MB).")
        #expect(model.toast?.seconds == 5)
        #expect(Self.pastes(posted).isEmpty)
        #expect(model.clipTransfer == nil)
    }

    @Test(arguments: [
        ("empty", "Your clipboard has no text", 3.0),
        ("tooLarge", "Your clipboard text is too large to send (limit 1 MB).", 5.0),
        ("failed", "Couldn't send to the Mac. Try again.", 5.0),
        ("hidden", "Couldn't send to the Mac. Try again.", 5.0),
    ])
    func eachPasteOutcomeHasItsToast(outcome: String, text: String, seconds: Double) async throws {
        let (model, _) = try Self.model()
        await Self.live(model)
        model.pasteToMac("to the Mac")
        _ = await model.handle(Self.clip("paste", outcome))
        #expect(model.toast?.text == text)
        #expect(model.toast?.seconds == seconds)
    }

    @Test func viewOnlyRefusesPasteWithItsCaption() async throws {
        let (model, posted) = try Self.model()
        await Self.live(model)
        model.setMode(.view)
        model.pasteToMac("to the Mac")
        #expect(Self.pastes(posted).isEmpty)
        #expect(model.clipTransfer == nil)
        #expect(DesktopClipboardPopover.viewOnlyCaption == "Turn on Control to paste to the Mac.")
        // Copy from Mac stays available in View Only: it sends nothing to the Mac's input.
        model.copyFromMac()
        #expect(posted.commands.last == "copyFromMac")
    }

    @Test func aSlowPasteShowsProgressUntilTheOutcome() async throws {
        let (model, _) = try Self.model()
        model.clipSlowAfter = .milliseconds(10)
        await Self.live(model)
        model.pasteToMac("to the Mac")
        #expect(await wait { model.toast?.text == "Sending to the Mac..." })
        _ = await model.handle(Self.clip("paste", "failed"))
        #expect(model.toast?.text == "Couldn't send to the Mac. Try again.")
    }

    /// The desktop's only pasteboard hook is the writer; a spy on it sees nothing on open, foreground, reconnect or a new
    /// hello. The model has no read path: the system paste control hands it text only on the user's tap.
    @Test func nothingTouchesThePasteboardOnItsOwn() async throws {
        let (model, posted) = try Self.model()
        var written: [String] = []
        model.writePasteboard = { written.append($0) }
        await Self.live(model)
        model.scene(.background)
        model.scene(.active)
        _ = await model.handle(Self.status("reconnecting"))
        _ = await model.handle(Self.status("streaming"))
        await Self.live(model)
        model.tryAgain()
        try await Task.sleep(for: .milliseconds(50))
        #expect(written.isEmpty)
        #expect(!posted.commands.contains("copyFromMac"))
        #expect(Self.pastes(posted).isEmpty)
    }

    /// The real page against a fake Mac: Paste to Mac sends one clip_put carrying the text, and the Mac's ok is the
    /// sent toast.
    @Test func scriptedPasteToMacSendsTheTextInAClipPut() async throws {
        let text = "To the Mac \u{2014} \u{2713}"
        let received = Received()
        let script = MacScript(
            probe: MacProbe(sessions: [], desktopAlways: true), sessionCaps: [:], desktopCap: "SCRIPTED-DESKTOP-CAP-c11c",
            terminal: [],
            desktop: [
                .expectClient("hello", { DesktopSliceTests.frameType($0) == "hello" }),
                .server(.text(try DesktopSliceTests.fixtureFrame("hello-server"))),
                .expectClient("offer", { message in
                    received.append("offer")
                    return DesktopSliceTests.frameType(message) == "offer"
                }),
                .expectClient("clip_put", { message in
                    guard case .text(let frame) = message else { return false }
                    received.append(frame)
                    return DesktopSliceTests.frameType(message) == "clip_put"
                }),
                .server(.text(#"{"type":"clip_result","xid":"x1","outcome":"ok"}"#)),
            ])
        let model = DesktopSessionModel(host: try MacHost("mac.example.invalid"), backend: ScriptedMacBackend(script: script))
        let host = ViewerWebHost(model: model)
        let window = try DesktopSliceTests.show(host)
        defer {
            host.tearDown()
            window.isHidden = true
        }

        #expect(await wait { model.mode == .control && received.all == ["offer"] })
        model.pasteToMac(text)
        #expect(await wait { model.toast?.text == "Sent to the Mac's clipboard. Tap Cmd, then type v to paste it there." })
        let put = try #require(received.all.last.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] })
        #expect(put["xid"] as? String == "x1")
        #expect(put["seq"] as? Int == 0)
        #expect(put["total"] as? Int == 1)
        #expect(put["len"] as? Int == text.utf8.count)
        #expect(put["text"] as? String == text)
        await model.stop()
    }
}
