import PorttyKit
import SwiftUI
import UIKit

/// The hidden soft-keyboard responder (CONTEXT D-13): typed text goes to the Mac as text, Backspace and Return as keys.
/// Only the Keyboard toggle and the key row's Hide key show or hide it; a stage tap never does (taps are clicks).
/// It sends small typed commands through the model; the page encodes them (RESEARCH Finding 9).
final class DesktopKeyInput: UIView, UIKeyInput {
    private(set) weak var model: DesktopSessionModel?
    /// One-shot Ctrl, Opt and Cmd from the key row; the next key or character takes them all.
    private(set) var modifiers = DesktopModifierState()
    private(set) lazy var keyRow = DesktopKeyRow(input: self, haptics: model?.haptics ?? LiveHapticSink.shared)
    /// Laptop mode's key row, hosted in the lower region (plan 06-07). A second instance, as the terminal's laptop KeyBar
    /// (plan 06-05): moving the accessory row into a view while UIKit still holds it as the accessory crashes.
    private var laptopRow: DesktopKeyRow?
    var laptopKeyRow: DesktopKeyRow {
        if let laptopRow { return laptopRow }
        let row = DesktopKeyRow(input: self, haptics: model?.haptics ?? LiveHapticSink.shared, laptop: true)
        row.refreshArmed(modifiers)
        laptopRow = row
        return row
    }

    /// Laptop mode: no input accessory, so only the lower region's key row shows. The host adds `laptopKeyRow` only
    /// after this turns true and removes it before it turns false.
    var keyRowHostedDirectly = false {
        didSet { if oldValue != keyRowHostedDirectly { reloadInputViews() } }
    }

    init(model: DesktopSessionModel) {
        self.model = model
        super.init(frame: .zero)
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // Nothing the keyboard offers may rewrite what reaches the Mac (T-03-25).
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .default

    override var canBecomeFirstResponder: Bool { true }

    /// A container swap (size-class change) takes this view out of the window, and UIKit resigns it before it leaves;
    /// the keyboard that was up comes back when the view is in a window again (plan 04-08 note).
    private var restoreKeyboard = false
    /// Set while the Keyboard toggle, the Hide key, capture or View Only hides the keyboard: that is never restored.
    private var hiding = false

    /// The model's show and hide switch (setKeyboard).
    func show(_ up: Bool) {
        if up { _ = becomeFirstResponder(); return }
        hiding = true
        _ = resignFirstResponder()
        hiding = false
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, restoreKeyboard else { return }
        restoreKeyboard = false
        DispatchQueue.main.async { [weak self] in
            guard let self, let model = self.model, model.mode == .control, !model.captureKeyboard else { return }
            _ = self.becomeFirstResponder()
        }
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            model?.keyboardUp = true
            laptopRow?.refreshKeyboard(up: true)
        }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            model?.keyboardUp = false
            laptopRow?.refreshKeyboard(up: false)
            // Nothing waits for a key that cannot come (the Mac viewer's keyboardDown).
            setModifiers(DesktopModifierState())
            // The hardware keyboard goes back to the capture view, unless something else took the first responder.
            DispatchQueue.main.async { [weak model] in model?.claimKeys() }
            if !hiding {
                // Kept only if the view left the window (a swap); another responder taking over is not restored.
                restoreKeyboard = true
                DispatchQueue.main.async { [weak self] in if self?.window != nil { self?.restoreKeyboard = false } }
            }
        }
        return resigned
    }

    /// The key row, only in Control (CONTEXT D-20), and not while laptop mode hosts its own.
    override var inputAccessoryView: UIView? { model?.mode == .control && !keyRowHostedDirectly ? keyRow : nil }

    /// A one-shot modifier key on the key row.
    func toggle(_ modifier: DesktopModifiers) {
        var next = modifiers
        next.toggle(modifier)
        setModifiers(next)
    }

    /// A key row key: one tap with every armed modifier, which then disarm.
    func tap(_ code: String) {
        model?.sendKey(code, mods: consume())
    }

    private func consume() -> DesktopModifiers {
        var next = modifiers
        let mods = next.consume()
        setModifiers(next)
        return mods
    }

    private func setModifiers(_ state: DesktopModifierState) {
        modifiers = state
        keyRow.refreshArmed(state)
        laptopRow?.refreshArmed(state)
    }

    /// Always true, so Backspace keeps firing with nothing typed here.
    var hasText: Bool { true }

    func insertText(_ text: String) {
        // A newline is the Return key; any text around it goes as text. Only the first piece takes the armed modifiers.
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { tap("Enter") }
            if !line.isEmpty { model?.sendText(String(line), mods: consume()) }
        }
    }

    func deleteBackward() {
        tap("Backspace")
    }

    // MARK: Hardware keys while the soft keyboard is up: the same handler as the capture view, never text

    /// One hardware press or release through the shared handler; true when it was handled (and so is not typed).
    func handleHardware(_ press: DesktopKeyPress, down: Bool) -> Bool {
        guard let keys = model?.hardwareKeys else { return false }
        return down ? keys.began(press) : keys.ended(press)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { press in
            // A press without a key is the semantic duplicate of a Cmd chord (Apple forum 799219).
            guard let key = press.key else { return false }
            return !handleHardware(DesktopKeyPress(key), down: true)
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { press in
            guard let key = press.key else { return false }
            return !handleHardware(DesktopKeyPress(key), down: false)
        }
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { press in
            guard let key = press.key else { return false }
            return !handleHardware(DesktopKeyPress(key), down: false)
        }
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }
}

/// Hosts the window-owned responder (ViewerWebHost.keyInput) in the desktop screen: a container swap re-parents the
/// same view, as ViewerWebView does with the web view.
struct DesktopKeyInputHost: UIViewRepresentable {
    let web: ViewerWebHost

    func makeUIView(context: Context) -> DesktopKeyInput { web.keyInput }

    func updateUIView(_ input: DesktopKeyInput, context: Context) {}
}
