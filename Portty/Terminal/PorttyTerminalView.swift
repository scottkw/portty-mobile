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

    private func applyInputViews() {
        // An empty input view keeps the view focusable for select, copy and find without raising the keyboard.
        inputView = isReadOnly ? UIView(frame: .zero) : nil
        inputAccessoryView = isReadOnly ? nil : keyBar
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
