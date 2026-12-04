import Foundation
import PorttyKit
import Testing
import UIKit
import WebKit
@testable import Portty

/// Hardware keys on a desktop and key capture (plan 04-11, IPAD-05, CONTEXT D-14, D-15): the handler is driven with
/// value presses, the model's posts are recorded, and key repeat runs on an injected scheduler. Nothing reaches a Mac.
@MainActor
@Suite("DesktopHardwareKeyTests")
struct DesktopHardwareKeyTests {
    /// Every command the model posts to the page, decoded.
    final class Posted {
        var all: [[String: Any]] = []
        var keys: [[String: Any]] { all.filter { ["keyEvent", "releaseKeys", "keyBlocked"].contains($0["c"] as? String) } }
        /// keyEvent as "code:d|u" ("r" added for a repeat), releaseKeys as "release:reason", keyBlocked as "blocked".
        var summary: [String] {
            keys.map { m in
                switch m["c"] as? String {
                case "releaseKeys": "release:\(m["reason"] as? String ?? "")"
                case "keyBlocked": "blocked"
                default: "\(m["code"] as? String ?? ""):\(m["down"] as? Bool == true ? "d" : "u")\(m["repeat"] as? Bool == true ? "r" : "")"
                }
            }
        }
    }

    /// Key repeat's timers, fired by hand.
    final class Scheduler {
        var pending: [(delay: Duration, fire: @MainActor () -> Void, id: Int)] = []
        var cancelled = 0
        private var next = 0

        func schedule(_ delay: Duration, _ fire: @escaping @MainActor () -> Void) -> () -> Void {
            next += 1
            let id = next
            pending.append((delay, fire, id))
            return { [weak self] in
                guard let self, let index = self.pending.firstIndex(where: { $0.id == id }) else { return }
                self.pending.remove(at: index)
                self.cancelled += 1
            }
        }

        @MainActor func fireNext() {
            guard !pending.isEmpty else { return }
            pending.removeFirst().fire()
        }
    }

    private static func event(_ e: String, _ d: String) -> String { #"{"v":1,"t":"event","e":"\#(e)","d":\#(d)}"# }

    /// A model in Control, live, with its posts recorded and repeat on a manual scheduler.
    private static func model() async throws -> (DesktopSessionModel, Posted, Scheduler) {
        let backend = ScriptedMacBackend(script: MacScript(
            probe: MacProbe(sessions: [], desktopAlways: true), sessionCaps: [:], desktopCap: "SCRIPTED-DESKTOP-CAP-7c2d",
            terminal: [], desktop: [], desktopOpenFailures: []))
        let name = "DesktopHardwareKeyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let model = DesktopSessionModel(
            host: try MacHost("mac.example.invalid"), backend: backend, touchStore: DesktopTouchModeStore(defaults: defaults))
        let posted = Posted()
        model.post = { text in
            if let fields = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
                posted.all.append(fields)
            }
        }
        _ = await model.handle(event("rights", #"{"control":true,"clipboard":true,"surface":true,"unlock":true,"audio":false}"#))
        _ = await model.handle(event("status", #"{"s":"streaming"}"#))
        let scheduler = Scheduler()
        model.hardwareKeys.schedule = scheduler.schedule
        posted.all.removeAll()
        return (model, posted, scheduler)
    }

    private static func press(_ usage: Int, _ characters: String = "", _ mods: KeyMods = KeyMods()) -> DesktopKeyPress {
        DesktopKeyPress(usage: usage, characters: characters, mods: mods)
    }

    private static let cmd = KeyMods(meta: true)
    private static let chord = KeyMods(ctrl: true, alt: true, meta: true)

    // MARK: Task 1 behaviour

    @Test func theCaptureViewIsNotATextInputAndCanBeFirstResponder() async throws {
        let (model, _, _) = try await Self.model()
        let view = DesktopKeyCaptureView(keys: model.hardwareKeys)
        #expect(!(view is UIKeyInput))
        #expect(!(view is UITextInput))
        #expect(view.canBecomeFirstResponder)
    }

    @Test func aKeyWithoutModifiersSendsOneDownThenOneUp() async throws {
        let (model, posted, _) = try await Self.model()
        #expect(model.hardwareKeys.began(Self.press(0x04, "a")))
        #expect(posted.summary == ["KeyA:d"])
        #expect(posted.keys.first?["key"] as? String == "a")
        #expect(model.hardwareKeys.ended(Self.press(0x04, "a")))
        #expect(posted.summary == ["KeyA:d", "KeyA:u"])
    }

    @Test func withCaptureOffACmdChordPassesOnAndSendsNothing() async throws {
        let (model, posted, _) = try await Self.model()
        #expect(!model.hardwareKeys.began(Self.press(0xE3, "", Self.cmd)))
        #expect(!model.hardwareKeys.began(Self.press(0x06, "c", Self.cmd)))
        #expect(!model.hardwareKeys.ended(Self.press(0x06, "c", Self.cmd)))
        #expect(posted.summary.isEmpty)
    }

    // MARK: Capture

    @Test func withCaptureOnCmdAndItsChordGoToTheMac() async throws {
        let (model, posted, _) = try await Self.model()
        model.startCapture()
        #expect(model.captureKeyboard)
        #expect(model.hardwareKeys.began(Self.press(0xE3, "", Self.cmd)))
        #expect(model.hardwareKeys.began(Self.press(0x06, "c", Self.cmd)))
        #expect(posted.summary == ["MetaLeft:d", "KeyC:d"])
        #expect(posted.keys.allSatisfy { $0["meta"] as? Bool == true })
    }

    @Test func startCaptureResignsTheSoftKeyboardAndClaimsTheKeys() async throws {
        let (model, _, _) = try await Self.model()
        var keyboard: [Bool] = []
        var claims = 0
        model.setKeyboard = { keyboard.append($0) }
        model.claimKeys = { claims += 1 }
        model.keyboardUp = true
        model.startCapture()
        #expect(keyboard == [false])
        #expect(claims == 1)
    }

    @Test func captureStartsOnlyInControl() async throws {
        let (model, _, _) = try await Self.model()
        model.setMode(.view)
        model.startCapture()
        #expect(!model.captureKeyboard)
    }

    @Test func theReleaseChordEndsCaptureAndIsNeverForwarded() async throws {
        let (model, posted, _) = try await Self.model()
        model.startCapture()
        #expect(model.hardwareKeys.began(Self.press(0x28, "\r", Self.chord)))
        #expect(!model.captureKeyboard)
        #expect(posted.summary == ["release:chord"])
        // The chord's own key-up goes nowhere either.
        _ = model.hardwareKeys.ended(Self.press(0x28, "\r", Self.chord))
        #expect(posted.summary == ["release:chord"])
    }

    @Test func heldModifiersAreReleasedAndTheirUpsSendNothingAfterARelease() async throws {
        let (model, posted, _) = try await Self.model()
        model.startCapture()
        _ = model.hardwareKeys.began(Self.press(0xE0, "", KeyMods(ctrl: true)))
        _ = model.hardwareKeys.began(Self.press(0xE2, "", KeyMods(ctrl: true, alt: true)))
        _ = model.hardwareKeys.began(Self.press(0xE3, "", Self.chord))
        _ = model.hardwareKeys.began(Self.press(0x28, "\r", Self.chord))
        #expect(!model.hardwareKeys.holding)
        _ = model.hardwareKeys.ended(Self.press(0xE3))
        _ = model.hardwareKeys.ended(Self.press(0xE2))
        _ = model.hardwareKeys.ended(Self.press(0xE0))
        #expect(posted.summary == ["ControlLeft:d", "AltLeft:d", "MetaLeft:d", "release:chord"])
    }

    @Test func inViewOnlyOrLockedKeysAreIgnoredWithTheBlockedNotice() async throws {
        let (model, posted, _) = try await Self.model()
        model.setMode(.view)
        posted.all.removeAll()
        #expect(model.hardwareKeys.began(Self.press(0x04, "a")))
        #expect(!model.hardwareKeys.ended(Self.press(0x04, "a")))
        #expect(posted.summary == ["blocked"])
        model.setMode(.control)
        model.apply(.state(.locked, locked: true))
        posted.all.removeAll()
        #expect(model.hardwareKeys.began(Self.press(0x04, "a")))
        #expect(posted.summary == ["blocked"])
    }

    /// Each automatic release ends capture with releaseKeys and its upstream reason, and stops any repeat.
    @Test(arguments: ["reconnecting", "final", "lock", "viewOnly", "background", "resignKey"])
    func captureEndsByItself(trigger: String) async throws {
        let (model, posted, scheduler) = try await Self.model()
        let view = DesktopKeyCaptureView(keys: model.hardwareKeys)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.addSubview(view)
        window.isHidden = false
        defer { window.isHidden = true }
        model.startCapture()
        _ = model.hardwareKeys.began(Self.press(0x51, ""))
        #expect(scheduler.pending.count == 1)
        posted.all.removeAll()
        let reason: String
        switch trigger {
        case "reconnecting":
            model.apply(.status(.reconnecting))
            reason = "disconnect"
        case "final":
            model.apply(.status(.desktopOff))
            reason = "disconnect"
        case "lock":
            model.apply(.state(.locked, locked: true))
            reason = "lock"
        case "viewOnly":
            model.setMode(.view)
            reason = "view-only"
        case "background":
            model.scene(.background)
            reason = "hidden"
        default:
            NotificationCenter.default.post(name: UIWindow.didResignKeyNotification, object: window)
            reason = "blur"
        }
        #expect(!model.captureKeyboard)
        #expect(posted.summary.first == "release:\(reason)")
        #expect(posted.summary.filter { $0.hasPrefix("release:") }.count == 1)
        #expect(scheduler.pending.isEmpty)
        #expect(!model.hardwareKeys.holding)
        // Only leaving the window (focus or background) leaves the notice for when the window is key again.
        #expect(model.releasedWhileUnfocused == (reason == "blur" || reason == "hidden"))
    }

    @Test func anotherWindowResigningKeyChangesNothing() async throws {
        let (model, posted, _) = try await Self.model()
        let view = DesktopKeyCaptureView(keys: model.hardwareKeys)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.addSubview(view)
        window.isHidden = false
        defer { window.isHidden = true }
        model.startCapture()
        NotificationCenter.default.post(name: UIWindow.didResignKeyNotification, object: UIWindow(windowScene: scene))
        #expect(model.captureKeyboard)
        #expect(posted.summary.isEmpty)
    }

    @Test func withoutCaptureAHeldKeyIsStillReleasedWhenTheWindowLosesFocus() async throws {
        let (model, posted, _) = try await Self.model()
        _ = model.hardwareKeys.began(Self.press(0xE1, "", KeyMods(shift: true)))
        model.releaseCapture(reason: .blur)
        #expect(posted.summary == ["ShiftLeft:d", "release:blur"])
        #expect(!model.releasedWhileUnfocused)
        // Nothing held, nothing captured: nothing to send.
        model.releaseCapture(reason: .blur)
        #expect(posted.summary == ["ShiftLeft:d", "release:blur"])
    }

    // MARK: Repeat

    @Test func aHeldKeyRepeatsAfter500msThenEvery50msUntilItsUp() async throws {
        let (model, posted, scheduler) = try await Self.model()
        _ = model.hardwareKeys.began(Self.press(0x51, ""))
        #expect(scheduler.pending.map(\.delay) == [.milliseconds(500)])
        scheduler.fireNext()
        #expect(scheduler.pending.map(\.delay) == [.milliseconds(50)])
        scheduler.fireNext()
        #expect(posted.summary == ["ArrowDown:d", "ArrowDown:dr", "ArrowDown:dr"])
        _ = model.hardwareKeys.ended(Self.press(0x51, ""))
        #expect(scheduler.pending.isEmpty)
        #expect(posted.summary == ["ArrowDown:d", "ArrowDown:dr", "ArrowDown:dr", "ArrowDown:u"])
    }

    @Test func modifiersAndCmdChordsNeverRepeat() async throws {
        let (model, _, scheduler) = try await Self.model()
        _ = model.hardwareKeys.began(Self.press(0xE1, "", KeyMods(shift: true)))
        #expect(scheduler.pending.isEmpty)
        model.startCapture()
        _ = model.hardwareKeys.began(Self.press(0x06, "c", Self.cmd))
        #expect(scheduler.pending.isEmpty)
    }

    @Test func aNewKeyTakesOverTheRepeat() async throws {
        let (model, _, scheduler) = try await Self.model()
        _ = model.hardwareKeys.began(Self.press(0x51, ""))
        _ = model.hardwareKeys.began(Self.press(0x04, "a"))
        #expect(scheduler.pending.count == 1)
        #expect(scheduler.cancelled == 1)
    }

    // MARK: Edit actions

    /// T-04-29 and DESK-07: Cmd+V while capturing is a Cmd+V key tap only; the device pasteboard is never read.
    @Test func pasteActionForwardsChordOnly() async throws {
        let (model, posted, _) = try await Self.model()
        let view = DesktopKeyCaptureView(keys: model.hardwareKeys)
        var written: [String] = []
        model.writePasteboard = { written.append($0) }
        model.startCapture()
        #expect(view.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil))
        view.paste(nil)
        #expect(posted.summary == ["MetaLeft:d", "KeyV:d", "KeyV:u", "MetaLeft:u"])
        #expect(!posted.all.contains { ["pasteToMac", "text"].contains($0["c"] as? String) })
        #expect(written.isEmpty)
    }

    @Test func copyCutAndSelectAllForwardTheirChordsAndCmdIsNotPressedTwiceWhenHeld() async throws {
        let (model, posted, _) = try await Self.model()
        let view = DesktopKeyCaptureView(keys: model.hardwareKeys)
        model.startCapture()
        view.copy(nil)
        view.cut(nil)
        view.selectAll(nil)
        #expect(posted.summary == [
            "MetaLeft:d", "KeyC:d", "KeyC:u", "MetaLeft:u", "MetaLeft:d", "KeyX:d", "KeyX:u", "MetaLeft:u",
            "MetaLeft:d", "KeyA:d", "KeyA:u", "MetaLeft:u",
        ])
        posted.all.removeAll()
        // Cmd physically held (its press already went to the Mac): only the key taps.
        _ = model.hardwareKeys.began(Self.press(0xE3, "", Self.cmd))
        view.copy(nil)
        #expect(posted.summary == ["MetaLeft:d", "KeyC:d", "KeyC:u"])
    }

    @Test func anEditActionRightAfterTheSameChordsPressIsNotSentTwice() async throws {
        let (model, posted, _) = try await Self.model()
        let view = DesktopKeyCaptureView(keys: model.hardwareKeys)
        model.startCapture()
        _ = model.hardwareKeys.began(Self.press(0xE3, "", Self.cmd))
        _ = model.hardwareKeys.began(Self.press(0x19, "v", Self.cmd))
        view.paste(nil)
        #expect(posted.summary == ["MetaLeft:d", "KeyV:d"])
    }

    @Test func withCaptureOffTheEditActionsAreDisabledAndSendNothing() async throws {
        let (model, posted, _) = try await Self.model()
        let view = DesktopKeyCaptureView(keys: model.hardwareKeys)
        for action in [
            #selector(UIResponderStandardEditActions.copy(_:)), #selector(UIResponderStandardEditActions.paste(_:)),
            #selector(UIResponderStandardEditActions.cut(_:)), #selector(UIResponderStandardEditActions.selectAll(_:)),
        ] {
            #expect(!view.canPerformAction(action, withSender: nil))
        }
        view.paste(nil)
        #expect(posted.summary.isEmpty)
    }

    // MARK: Responders

    /// The soft-keyboard responder sends hardware presses through the same handler; a handled press is not text.
    @Test func theSoftKeyboardResponderForwardsHardwarePressesThroughTheHandler() async throws {
        let (model, posted, _) = try await Self.model()
        let input = DesktopKeyInput(model: model)
        #expect(input.handleHardware(Self.press(0x29, "\u{1B}"), down: true))
        #expect(input.handleHardware(Self.press(0x29, "\u{1B}"), down: false))
        #expect(!input.handleHardware(Self.press(0x06, "c", Self.cmd), down: true))
        #expect(posted.summary == ["Escape:d", "Escape:u"])
        #expect(!posted.all.contains { $0["c"] as? String == "text" })
    }

    /// WebKit's own views hold the keyboard (the capture view inside the web view does not count).
    private static func webViewHoldsKeys(_ web: UIView) -> Bool {
        func walk(_ view: UIView) -> Bool {
            !(view is DesktopKeyCaptureView) && (view.isFirstResponder || view.subviews.contains(where: walk))
        }
        return walk(web)
    }

    private static func settle() async {
        for _ in 0..<5 { await Task.yield(); try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// CONTEXT D-14, RESEARCH Pitfall 6: across start, release and soft-keyboard toggling the web view never holds the
    /// keyboard; if it takes it, the capture view takes it straight back.
    @Test func webViewNeverFirstResponder() async throws {
        let (model, _, _) = try await Self.model()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 400)
        let web = WKWebView(frame: window.bounds)
        let capture = DesktopKeyCaptureView(keys: model.hardwareKeys)
        capture.webView = web
        model.claimKeys = { [weak capture] in capture?.claim() }
        let input = DesktopKeyInput(model: model)
        model.setKeyboard = { [weak input] up in _ = up ? input?.becomeFirstResponder() : input?.resignFirstResponder() }
        // As ViewerWebHost installs it: inside the web view.
        web.addSubview(capture)
        window.addSubview(web)
        window.addSubview(input)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        await Self.settle()
        #expect(capture.isFirstResponder)
        #expect(!Self.webViewHoldsKeys(web))

        // WebKit takes the keyboard (as a tap may): it comes straight back.
        _ = web.becomeFirstResponder()
        await Self.settle()
        #expect(capture.isFirstResponder)
        #expect(!Self.webViewHoldsKeys(web))

        model.setKeyboard(true)
        #expect(input.isFirstResponder)
        model.startCapture()
        await Self.settle()
        #expect(capture.isFirstResponder)
        #expect(!Self.webViewHoldsKeys(web))
        model.releaseCapture(reason: .menu)
        model.setKeyboard(true)
        model.setKeyboard(false)
        await Self.settle()
        #expect(capture.isFirstResponder)
        #expect(!Self.webViewHoldsKeys(web))
    }

    // MARK: Plan 04-12 toasts and the soft keyboard across a container swap

    /// UI-SPEC: a Cmd chord with no app command and capture off shows the hint at most once per 10 s, on iPad only.
    @Test func theCmdHintShowsAtMostOncePer10sOnIPadOnly() async throws {
        let (model, posted, _) = try await Self.model()
        var clock = ContinuousClock.now
        model.hardwareKeys.now = { clock }
        model.isPad = false
        #expect(!model.hardwareKeys.began(Self.press(0x0E, "k", Self.cmd)))
        #expect(model.toast == nil)
        model.isPad = true
        // Cmd+N and Cmd+1 are app commands: no hint.
        _ = model.hardwareKeys.began(Self.press(0x11, "n", Self.cmd))
        _ = model.hardwareKeys.began(Self.press(0x1E, "1", Self.cmd))
        #expect(model.toast == nil)
        _ = model.hardwareKeys.began(Self.press(0x0E, "k", Self.cmd))
        let first = try #require(model.toast)
        #expect(first.text == DesktopSessionModel.cmdHintToast && first.seconds == 3)
        clock += .seconds(9)
        _ = model.hardwareKeys.began(Self.press(0x0E, "k", Self.cmd))
        #expect(model.toast?.id == first.id)
        clock += .seconds(1)
        _ = model.hardwareKeys.began(Self.press(0x0E, "k", Self.cmd))
        #expect(model.toast?.id != first.id)
        // Capture on: the chord goes to the Mac and no hint.
        model.clearToast(model.toast!.id)
        clock += .seconds(20)
        model.startCapture()
        _ = model.hardwareKeys.began(Self.press(0x0E, "k", Self.cmd))
        #expect(model.toast == nil)
        #expect(posted.summary.contains("KeyK:d"))
    }

    /// After an automatic release the notice shows once, the next time the window is key; a menu release shows none.
    @Test func theReleasedNoticeShowsOnceWhenTheWindowIsKeyAgain() async throws {
        let (model, _, _) = try await Self.model()
        model.startCapture()
        model.releaseCapture(reason: .menu)
        model.windowBecameKey()
        #expect(model.toast == nil)
        model.startCapture()
        model.releaseCapture(reason: .blur)
        #expect(model.releasedWhileUnfocused)
        model.windowBecameKey()
        let toast = try #require(model.toast)
        #expect(toast.text == DesktopSessionModel.releasedToast && toast.seconds == 3)
        #expect(!model.releasedWhileUnfocused)
        model.windowBecameKey()
        #expect(model.toast?.id == toast.id)
        // Back from the background (no didBecomeKey): the scene's active phase shows it.
        model.startCapture()
        model.scene(.background)
        #expect(!model.captureKeyboard)
        model.scene(.active)
        #expect(model.toast?.text == DesktopSessionModel.releasedToast && model.toast?.id != toast.id)
    }

    /// Plan 04-08 note: a size-class change re-parents the soft keyboard's responder; the keyboard that was up comes back.
    @Test func theSoftKeyboardStaysUpAcrossAContainerSwap() async throws {
        let (model, _, _) = try await Self.model()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 400)
        let split = UIView(), stack = UIView()
        window.addSubview(split)
        window.addSubview(stack)
        let input = DesktopKeyInput(model: model)
        split.addSubview(input)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        #expect(input.becomeFirstResponder())
        // Old container torn down first, then the new one adds the same view.
        input.removeFromSuperview()
        #expect(!input.isFirstResponder)
        stack.addSubview(input)
        await Self.settle()
        #expect(input.isFirstResponder)
        #expect(model.keyboardUp)
        // Moved straight into the new container.
        split.addSubview(input)
        await Self.settle()
        #expect(input.isFirstResponder)
        // Hidden on purpose: a swap does not raise it.
        input.show(false)
        input.removeFromSuperview()
        stack.addSubview(input)
        await Self.settle()
        #expect(!input.isFirstResponder)
    }
}
