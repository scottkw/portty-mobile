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

/// The desktop's hardware key handler (CONTEXT D-14): keys without Cmd go to the page as keyEvent down and up through
/// the model; Cmd chords stay the app's shortcuts. Shared by the capture view and the soft-keyboard responder, so one
/// set of held keys is tracked whichever responder has the keyboard. Key payloads are never logged.
@MainActor
final class DesktopHardwareKeys {
    weak var model: DesktopSessionModel?
    /// The keys sent down and not yet up, by usage: an up goes to the Mac only for a key whose down did.
    private var downs: [Int: String] = [:]

    /// Something is held on the Mac by this handler.
    var holding: Bool { !downs.isEmpty }

    /// A key went down. True when it was handled here and must not reach the rest of the responder chain.
    func began(_ press: DesktopKeyPress) -> Bool {
        guard let model, let code = HIDKeyCodes.domCode(usage: press.usage), !press.mods.meta else { return false }
        let key = HIDKeyCodes.domKey(usage: press.usage, characters: press.characters)
        downs[press.usage] = key
        model.keyEvent(code: code, key: key, down: true, repeat: false, mods: Self.mods(press, down: true))
        return true
    }

    /// A key went up (or was cancelled). True when its down was sent, so its up was too.
    func ended(_ press: DesktopKeyPress) -> Bool {
        guard let key = downs.removeValue(forKey: press.usage), let code = HIDKeyCodes.domCode(usage: press.usage)
        else { return false }
        model?.keyEvent(code: code, key: key, down: false, repeat: false, mods: Self.mods(press, down: false))
        return true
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
        if window != nil { DispatchQueue.main.async { [weak self] in self?.claim() } }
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
