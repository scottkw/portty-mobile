import PorttyKit
import SwiftTerm
import UIKit

/// SwiftTerm's view plus the key bar's one-shot modifiers and read-only input suppression. Every key is one
/// `send(data:)` call, so the model sends one input frame per key (CONTEXT wire rule).
final class PorttyTerminalView: TerminalView {
    private(set) var modifiers = KeyModifierState()
    /// Whether the program asked for mouse reports (plan 02-14's gestures read it).
    private(set) var mouseReportingActive = false

    var onModifiersChanged: (() -> Void)?
    /// Typing or a key press was dropped because the session is read-only.
    var onBlockedInput: (() -> Void)?
    /// Plan 02-14's copy override reports a copy here.
    var onCopied: (() -> Void)?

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

    nonisolated override func mouseModeChanged(source: Terminal) {
        super.mouseModeChanged(source: source)
        let active = source.mouseMode != .off
        Task { @MainActor [weak self] in self?.mouseReportingActive = active }
    }
}
