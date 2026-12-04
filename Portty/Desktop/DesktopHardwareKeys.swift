import PorttyKit
import SwiftUI
import UIKit

/// One hardware key press or release as plain values (tests build these; the capture view maps each UIKey).
struct DesktopKeyPress: Equatable {
    let usage: Int
    /// The typed characters, or the characters ignoring modifiers when Ctrl turns them into control characters.
    let characters: String
    let mods: KeyMods

    init(usage: Int, characters: String, mods: KeyMods = KeyMods()) {
        self.usage = usage
        self.characters = characters
        self.mods = mods
    }

    init(_ key: UIKey) {
        let flags = key.modifierFlags
        let typed = key.characters
        let control = typed.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
        self.init(
            usage: key.keyCode.rawValue, characters: control || typed.isEmpty ? key.charactersIgnoringModifiers : typed,
            mods: KeyMods(
                shift: flags.contains(.shift), ctrl: flags.contains(.control), alt: flags.contains(.alternate),
                meta: flags.contains(.command), caps: flags.contains(.alphaShift)))
    }
}

/// The desktop's hardware key handler (CONTEXT D-14, D-15). Without capture, keys without Cmd go to the page as keyEvent
/// down and up through the model and Cmd chords stay the app's shortcuts; with capture on, every key goes, Cmd included,
/// until the release chord. Shared by the capture view and the soft-keyboard responder, so one set of held keys is
/// tracked whichever responder has the keyboard. Key payloads are never logged.
@MainActor
final class DesktopHardwareKeys {
    weak var model: DesktopSessionModel?
    /// Runs `fire` after a delay and returns its cancel (key repeat's timer; tests fire it by hand).
    var schedule: (Duration, @escaping @MainActor () -> Void) -> () -> Void = { delay, fire in
        let task = Task { @MainActor in
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { fire() }
        }
        return { task.cancel() }
    }
    var now: () -> ContinuousClock.Instant = { .now }

    /// A desktop browser's key repeat, which the Mac accepts (input-v1.jsonl key-repeat).
    static let repeatDelay = Duration.milliseconds(500)
    static let repeatInterval = Duration.milliseconds(50)

    /// The keys sent down and not yet up, by usage: an up goes to the Mac only for a key whose down did.
    private var downs: [Int: (key: String, mods: KeyMods)] = [:]
    private var repeating: (usage: Int, cancel: () -> Void)?
    /// The last Cmd chord sent from a press, so an edit action UIKit derives from the same keys is not sent again.
    private var lastChord: (usage: Int, at: ContinuousClock.Instant)?

    /// Something is held on the Mac by this handler.
    var holding: Bool { !downs.isEmpty }

    /// A key went down. True when it was handled here and must not reach the rest of the responder chain.
    func began(_ press: DesktopKeyPress) -> Bool {
        guard let model, let code = HIDKeyCodes.domCode(usage: press.usage) else { return false }
        let modifier = HIDKeyCodes.isModifier(usage: press.usage)
        switch KeyCaptureRules.route(
            usage: press.usage, mods: press.mods, captureOn: model.captureKeyboard, canControl: model.canSendKeys) {
        case .appShortcut:
            return false
        case .releaseChord:
            model.releaseCapture(reason: .chord)
            return true
        case .ignore:
            // The View Only or locked notice (the page shows it at most once per 10 s).
            if !modifier { model.keyBlocked() }
            return true
        case .forward:
            break
        }
        let key = HIDKeyCodes.domKey(usage: press.usage, characters: press.characters)
        let mods = Self.mods(press, down: true)
        stopRepeat()
        downs[press.usage] = (key, mods)
        model.keyEvent(code: code, key: key, down: true, repeat: false, mods: mods)
        if modifier { return true }
        if press.mods.meta {
            // The page sends a Cmd chord as a tap, and it never repeats (the Mac viewer's rule).
            lastChord = (press.usage, now())
        } else {
            repeating = (press.usage, schedule(Self.repeatDelay) { [weak self] in self?.repeatTick(press.usage) })
        }
        return true
    }

    /// A key went up (or was cancelled). True when its down was sent, so its up was too.
    func ended(_ press: DesktopKeyPress) -> Bool {
        if repeating?.usage == press.usage { stopRepeat() }
        guard let down = downs.removeValue(forKey: press.usage), let code = HIDKeyCodes.domCode(usage: press.usage)
        else { return false }
        model?.keyEvent(code: code, key: down.key, down: false, repeat: false, mods: Self.mods(press, down: false))
        return true
    }

    /// Copy, Paste, Cut or Select All while capturing: the Cmd chord as a tap (Cmd down unless held, the key down and up,
    /// Cmd up). The pasteboard is never read: the clipboard stays explicit (DESK-07).
    func forwardChord(usage: Int, key: String) {
        guard let model, model.captureKeyboard, model.canSendKeys, let code = HIDKeyCodes.domCode(usage: usage) else { return }
        if let last = lastChord, last.usage == usage, now() - last.at < .milliseconds(500) { return }
        let cmd = KeyMods(meta: true)
        let pressCmd = downs[0xE3] == nil && downs[0xE7] == nil
        if pressCmd { model.keyEvent(code: "MetaLeft", key: "Meta", down: true, repeat: false, mods: cmd) }
        model.keyEvent(code: code, key: key, down: true, repeat: false, mods: cmd)
        model.keyEvent(code: code, key: key, down: false, repeat: false, mods: cmd)
        if pressCmd { model.keyEvent(code: "MetaLeft", key: "Meta", down: false, repeat: false, mods: KeyMods()) }
    }

    /// After a release on the Mac: nothing is held and nothing repeats.
    func reset() {
        stopRepeat()
        downs.removeAll()
        lastChord = nil
    }

    private func repeatTick(_ usage: Int) {
        guard repeating?.usage == usage, let down = downs[usage], let code = HIDKeyCodes.domCode(usage: usage) else { return }
        model?.keyEvent(code: code, key: down.key, down: true, repeat: true, mods: down.mods)
        repeating = (usage, schedule(Self.repeatInterval) { [weak self] in self?.repeatTick(usage) })
    }

    private func stopRepeat() {
        repeating?.cancel()
        repeating = nil
    }

    /// A modifier key's own bit is set on its down and clear on its up, as a DOM KeyboardEvent has it.
    private static func mods(_ press: DesktopKeyPress, down: Bool) -> KeyMods {
        var mods = press.mods
        switch press.usage {
        case 0xE0, 0xE4: mods.ctrl = down
        case 0xE1, 0xE5: mods.shift = down
        case 0xE2, 0xE6: mods.alt = down
        case 0xE3, 0xE7: mods.meta = down
        default: break
        }
        return mods
    }
}

/// The first responder over the desktop stage. It adopts no text-input protocol, so it raises no soft keyboard and the
/// web view never takes the keyboard (CONTEXT D-14, RESEARCH Pitfall 6).
final class DesktopKeyCaptureView: UIView {
    let keys: DesktopHardwareKeys
    /// The stage's web view: if it ever takes first responder from this view, this view takes it back.
    weak var webView: UIView?

    init(keys: DesktopHardwareKeys) {
        self.keys = keys
        super.init(frame: .zero)
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var canBecomeFirstResponder: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: UIWindow.didResignKeyNotification, object: nil)
        center.removeObserver(self, name: UIWindow.didBecomeKeyNotification, object: nil)
        guard let window else { return }
        center.addObserver(self, selector: #selector(windowResignedKey), name: UIWindow.didResignKeyNotification, object: window)
        center.addObserver(self, selector: #selector(windowBecameKey), name: UIWindow.didBecomeKeyNotification, object: window)
        DispatchQueue.main.async { [weak self] in self?.claim() }
    }

    /// This window lost key focus: capture ends and nothing stays held on the Mac (CONTEXT D-15).
    @objc private func windowResignedKey() {
        keys.model?.releaseCapture(reason: .blur)
    }

    @objc private func windowBecameKey() {
        claim()
    }

    /// Takes the keyboard when the desktop shows, unless a text input holds it (the soft keyboard, a sheet's field).
    func claim() {
        guard window != nil, !isFirstResponder else { return }
        // Only a text input keeps the keyboard from it (the soft keyboard, a sheet's field); WebKit's never does.
        if let current = UIResponder.current, current.isFirstResponder, current is UIKeyInput, !inWebView(current) { return }
        _ = becomeFirstResponder()
    }

    private func inWebView(_ responder: UIResponder) -> Bool {
        guard let view = responder as? UIView, let webView else { return false }
        return view.isDescendant(of: webView)
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        // WebKit may make its content view first responder on a tap; the keyboard comes straight back (D-14).
        if resigned { DispatchQueue.main.async { [weak self] in self?.claim() } }
        return resigned
    }

    // MARK: Edit actions (Cmd+C, V, X and A may arrive as these rather than as presses, RESEARCH A5)

    private static let editChords: [Selector: (usage: Int, key: String)] = [
        #selector(UIResponderStandardEditActions.copy(_:)): (0x06, "c"),
        #selector(UIResponderStandardEditActions.paste(_:)): (0x19, "v"),
        #selector(UIResponderStandardEditActions.cut(_:)): (0x1B, "x"),
        #selector(UIResponderStandardEditActions.selectAll(_:)): (0x04, "a"),
    ]

    /// Only while capturing; otherwise the Edit menu's items show disabled on a desktop (clipboard stays explicit).
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if Self.editChords[action] != nil { return keys.model?.captureKeyboard == true }
        return super.canPerformAction(action, withSender: sender)
    }

    override func copy(_ sender: Any?) { forward(#selector(UIResponderStandardEditActions.copy(_:))) }
    override func paste(_ sender: Any?) { forward(#selector(UIResponderStandardEditActions.paste(_:))) }
    override func cut(_ sender: Any?) { forward(#selector(UIResponderStandardEditActions.cut(_:))) }
    override func selectAll(_ sender: Any?) { forward(#selector(UIResponderStandardEditActions.selectAll(_:))) }

    private func forward(_ action: Selector) {
        guard let chord = Self.editChords[action] else { return }
        keys.forwardChord(usage: chord.usage, key: chord.key)
    }

    // MARK: Presses

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { press in
            // A press without a key is the semantic duplicate of a Cmd chord (Apple forum 799219).
            guard let key = press.key else { return false }
            return !keys.began(DesktopKeyPress(key))
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { press in
            guard let key = press.key else { return false }
            return !keys.ended(DesktopKeyPress(key))
        }
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { press in
            guard let key = press.key else { return false }
            return !keys.ended(DesktopKeyPress(key))
        }
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }
}

extension UIResponder {
    private nonisolated(unsafe) static weak var found: UIResponder?

    /// The key window's first responder, if any.
    @MainActor static var current: UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(recordFirstResponder), to: nil, from: nil, for: nil)
        return found
    }

    @objc private func recordFirstResponder() { UIResponder.found = self }
}

/// Hosts the capture view in the desktop screen and gives the model its claim switch.
struct DesktopKeyCaptureHost: UIViewRepresentable {
    let model: DesktopSessionModel
    let webView: UIView

    func makeUIView(context: Context) -> DesktopKeyCaptureView {
        let view = DesktopKeyCaptureView(keys: model.hardwareKeys)
        view.webView = webView
        model.claimKeys = { [weak view] in view?.claim() }
        return view
    }

    func updateUIView(_ view: DesktopKeyCaptureView, context: Context) {
        view.webView = webView
    }
}
