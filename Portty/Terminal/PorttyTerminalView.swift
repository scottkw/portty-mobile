import PorttyKit
import SwiftTerm
import UIKit

/// SwiftTerm's view plus the key bar's one-shot modifiers and read-only input suppression. Every key is one
/// `send(data:)` call, so the model sends one input frame per key (CONTEXT wire rule).
final class PorttyTerminalView: TerminalView {
    private(set) var modifiers = KeyModifierState()
    /// Whether the program asked for mouse reports; the container switches its pan rule and tap highlight on it.
    private(set) var mouseReportingActive = false {
        didSet { if oldValue != mouseReportingActive { onMouseReportingChanged?(mouseReportingActive) } }
    }
    var onMouseReportingChanged: ((Bool) -> Void)?

    var onModifiersChanged: (() -> Void)?
    /// Typing or a key press was dropped because the session is read-only.
    var onBlockedInput: (() -> Void)?
    /// A copy put non-empty selected text on the pasteboard.
    var onCopied: (() -> Void)?
    /// The bytes of one paste, already bracketed and sanitised by SwiftTerm. The model sends them with relay.paste.
    var onPaste: ((Data) -> Void)?
    /// The terminal became or stopped being first responder (the toolbar keyboard toggle).
    var onFocusChanged: ((Bool) -> Void)?

    /// Collects what SwiftTerm sends while `paste(text:)` runs. Touched on the main thread only.
    nonisolated(unsafe) private var pasteCapture: [UInt8]?

    /// Installed as the input accessory while the session is writable.
    var keyBar: KeyBar? {
        didSet { applyInputViews() }
    }

    /// Read-only: no soft keyboard and no key bar, input dropped; selection, copy and find still work (TERM-09).
    var isReadOnly = false {
        didSet { if oldValue != isReadOnly { applyInputViews() } }
    }

    /// Laptop mode's own bar (plan 06-05), a subview of the lower region. A second instance: UIKit applies input-view
    /// changes on a delayed task that still held the accessory bar after it moved, and crashed adding it back.
    var laptopKeyBar: KeyBar?

    /// Laptop mode: no input accessory, so only the lower region's bar shows. The host adds `laptopKeyBar` only after
    /// this turns true and removes it before it turns false.
    var keyBarHostedDirectly = false {
        didSet { if oldValue != keyBarHostedDirectly { applyInputViews() } }
    }

    private func applyInputViews() {
        // An empty input view keeps the view focusable for select, copy and find without raising the keyboard.
        inputView = isReadOnly ? UIView(frame: .zero) : nil
        inputAccessoryView = isReadOnly || keyBarHostedDirectly ? nil : keyBar
        reloadInputViews()
    }

    override func insertText(_ text: String) {
        guard !isReadOnly else {
            onBlockedInput?()
            return
        }
        if !modifiers.armed.isEmpty {
            let bytes = modifiers.encode(text: text)
            onModifiersChanged?()
            if let bytes {
                send(data: bytes[...])
                return
            }
        }
        super.insertText(text)
    }

    /// A key-bar press. Modifier keys toggle; plain arrows go through SwiftTerm so application cursor mode holds.
    func press(_ key: KeyBarKey) {
        guard !isReadOnly else {
            onBlockedInput?()
            return
        }
        let bytes = modifiers.encode(key)
        onModifiersChanged?()
        if let bytes {
            send(data: bytes[...])
            return
        }
        switch key {
        case .up: sendKeyUp()
        case .down: sendKeyDown()
        case .left: sendKeyLeft()
        case .right: sendKeyRight()
        default: break
        }
    }

    // MARK: Hardware keyboard (IPAD-02)

    /// The read-only toast's clock (tests inject one).
    var now: () -> ContinuousClock.Instant = { .now }
    private var lastBlockedKey: ContinuousClock.Instant?
    private static let modifierKeys: Set<UIKeyboardHIDUsage> = [
        .keyboardLeftShift, .keyboardRightShift, .keyboardLeftControl, .keyboardRightControl, .keyboardLeftAlt,
        .keyboardRightAlt, .keyboardLeftGUI, .keyboardRightGUI, .keyboardCapsLock,
    ]

    /// One hardware key press. Returns true when the key was handled here and must not reach SwiftTerm. Everything
    /// else (Esc, Tab, arrows, Home, End, Ctrl+letter, Ctrl+[) stays SwiftTerm's: application cursor mode, the kitty
    /// keyboard protocol and held-key repeat live there.
    func handleHardwareKey(usage: UIKeyboardHIDUsage, charactersIgnoringModifiers: String, modifiers: UIKeyModifierFlags) -> Bool {
        if modifiers.contains(.command) {
            // SwiftTerm toggles Option-as-Meta off on Cmd+Option+O; it stays on (D-09). Other Cmd chords go to the
            // menu commands (D-13), read-only or not: SwiftTerm skips them.
            return modifiers.contains(.alternate) && charactersIgnoringModifiers.lowercased() == "o"
        }
        if isReadOnly {
            guard !Self.modifierKeys.contains(usage) else { return false }
            blockedHardwareKey()
            return true
        }
        if modifiers.contains(.alternate), !modifiers.contains(.control),
           let bytes = MetaChord.encode(
               base: charactersIgnoringModifiers, shift: modifiers.contains(.shift), capsLock: modifiers.contains(.alphaShift)) {
            // shortcut: no held-key repeat for Option+Shift chords (SwiftTerm's repeat is internal).
            send(data: bytes[...])
            return true
        }
        return false
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { press in
            // A press without a key is the semantic duplicate of a Cmd chord (Apple forum 799219).
            guard let key = press.key else { return false }
            return !handleHardwareKey(
                usage: key.keyCode, charactersIgnoringModifiers: key.charactersIgnoringModifiers, modifiers: key.modifierFlags)
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    /// The read-only toast at most once per 3 s, however fast the keys come (UI-SPEC).
    private func blockedHardwareKey() {
        let time = now()
        if let last = lastBlockedKey, time - last < .seconds(3) { return }
        lastBlockedKey = time
        onBlockedInput?()
    }

    /// Tab, Shift+Tab and Esc with priority over system behaviour (D-08), for a press the responder chain passes up.
    /// UIKit offers a key to the first responder's pressesBegan before any key command (Simulator trace, plan 04-04),
    /// and SwiftTerm consumes these three there, so a key sends one frame by one path; no per-press marker is needed.
    override var keyCommands: [UIKeyCommand]? {
        let commands = [
            UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(priorityTab)),
            UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(priorityBackTab)),
            UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(priorityEscape)),
        ]
        for command in commands { command.wantsPriorityOverSystemBehavior = true }
        return (super.keyCommands ?? []) + commands
    }

    private static let prioritySelectors: Set<Selector> = [
        #selector(priorityTab), #selector(priorityBackTab), #selector(priorityEscape),
    ]

    /// SwiftTerm's canPerformAction refuses every selector it does not know, which hid a responder's own key commands
    /// (#483), and it is public, not open, so it cannot be overridden here. UIKit resolves a command's target through
    /// this method (a Cmd+J test command fired once it answered self).
    override func target(forAction action: Selector, withSender sender: Any?) -> Any? {
        Self.prioritySelectors.contains(action) ? self : super.target(forAction: action, withSender: sender)
    }

    // shortcut: the fallback sends legacy bytes, not kitty keyboard events; SwiftTerm's own path encodes those.
    @objc func priorityTab() { sendPriority([0x09]) }
    @objc func priorityBackTab() { sendPriority(EscapeSequences.cmdBackTab) }
    @objc func priorityEscape() { sendPriority([0x1B]) }

    private func sendPriority(_ bytes: [UInt8]) {
        guard !isReadOnly else {
            blockedHardwareKey()
            return
        }
        send(data: bytes[...])
    }

    /// Pastes `text` the way SwiftTerm pastes the clipboard (bracketed paste, paste safety), but hands the bytes to
    /// `onPaste` instead of the typed-input path, so the model can acknowledge and warn (TERM-07).
    func paste(text: String) {
        guard !isReadOnly else {
            onBlockedInput?()
            return
        }
        guard !text.isEmpty else { return }
        // SwiftTerm delivers sends to the delegate asynchronously, so the bytes are taken where it encodes them.
        pasteCapture = []
        pasteText(text)
        let bytes = pasteCapture ?? []
        pasteCapture = nil
        if !bytes.isEmpty { onPaste?(Data(bytes)) }
    }

    /// Edit-menu Paste. shortcut: skips SwiftTerm's kitty clipboard paste events (mode 5522); add them if a Mac program uses them.
    override func paste(_ sender: Any?) {
        paste(text: UIPasteboard.general.string ?? "")
    }

    /// Copies only a non-empty selection, so an empty Copy neither clears the pasteboard nor shows "Copied".
    override func copy(_ sender: Any?) {
        guard let text = getSelection(), !text.isEmpty else { return }
        super.copy(sender)
        onCopied?()
    }

    nonisolated override func send(source: Terminal, data: ArraySlice<UInt8>) {
        if Thread.isMainThread, pasteCapture != nil {
            pasteCapture?.append(contentsOf: data)
            return
        }
        super.send(source: source, data: data)
    }

    /// SwiftTerm reports `scrolled` for its own scroll calls but not for a finger drag of this scroll view, so Jump
    /// to Bottom never appeared after a one-finger scroll back (F2). Only user scrolling reports, not layout.
    override var contentOffset: CGPoint {
        didSet {
            if isTracking || isDecelerating { terminalDelegate?.scrolled(source: self, position: scrollPosition) }
        }
    }

    @discardableResult
    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        onFocusChanged?(isFirstResponder)
        return became
    }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        onFocusChanged?(isFirstResponder)
        return resigned
    }

    nonisolated override func mouseModeChanged(source: Terminal) {
        super.mouseModeChanged(source: source)
        let active = source.mouseMode != .off
        Task { @MainActor [weak self] in self?.mouseReportingActive = active }
    }
}
