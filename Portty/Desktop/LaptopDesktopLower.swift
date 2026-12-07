import SwiftUI
import UIKit

/// Laptop mode's lower region for a desktop below the pad (CONTEXT D-14, UI-SPEC "Laptop mode: desktop"): the key row,
/// pinned to the bottom of the lower region. DuoSurfaceLayout bottom-anchors it in the container and keeps it on top of
/// the keyboard, so it rides on the keyboard, which covers the pad, when it shows (D-15).
struct LaptopDesktopLower: View {
    let input: DesktopKeyInput

    var body: some View {
        KeyRowSlot(input: input)
            .frame(height: DesktopKeyRow.height)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("laptop.lower")
    }
}

/// Hosts the responder's laptop key row as a subview. The input accessory goes away (keyRowHostedDirectly) before the
/// row is added and comes back only after it has left, so one key row shows at a time (as KeyBarSlot, plan 06-05).
private struct KeyRowSlot: UIViewRepresentable {
    let input: DesktopKeyInput

    func makeUIView(context: Context) -> KeyRowSlotView { KeyRowSlotView(input: input) }

    func updateUIView(_ slot: KeyRowSlotView, context: Context) {}

    static func dismantleUIView(_ slot: KeyRowSlotView, coordinator: ()) {
        slot.release()
    }
}

final class KeyRowSlotView: UIView {
    private let input: DesktopKeyInput

    init(input: DesktopKeyInput) {
        self.input = input
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Next turn, like KeyBarSlotView: reloading the input views inside SwiftUI's update can re-enter it.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, window != nil else { return }
            let row = input.laptopKeyRow
            guard row.superview !== self else { return }
            input.keyRowHostedDirectly = true
            row.refreshKeyboard(up: input.isFirstResponder)
            row.removeFromSuperview()
            addSubview(row)
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let row = input.laptopKeyRow
        if row.superview === self { row.frame = bounds }
    }

    func release() {
        let row = input.laptopKeyRow
        guard row.superview === self else { return }
        row.removeFromSuperview()
        // A slot that replaced this one may already hold the row by then.
        DispatchQueue.main.async { [input] in if row.superview == nil { input.keyRowHostedDirectly = false } }
    }
}
