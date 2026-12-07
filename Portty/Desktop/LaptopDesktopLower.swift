import SwiftUI
import UIKit

/// Laptop mode's desktop rules (CONTEXT D-14, UI-SPEC "Laptop mode, desktop lower region"): what the lower region shows
/// and which chrome has no meaning there.
enum LaptopDesktopChrome {
    enum LowerContent: Equatable {
        case padAndKeyRow(enabled: Bool)
        case message(String)
    }

    /// View Only and a guest without control explain themselves in place of the pad and key row (the caller passes
    /// them only once the Mac's rights are known). Otherwise, before the picture is live (connecting, reconnecting,
    /// can't reach, a guest at the Admit prompt or after its ending) the pad and key row wait, disabled, while the stage
    /// shows the Phase 3 card or banner.
    static func lowerContent(viewOnly: Bool, guestWithoutControl: Bool, live: Bool) -> LowerContent {
        if viewOnly { return .message("View Only is on. Switch to Control in Desktop Options to use the trackpad.") }
        if guestWithoutControl { return .message("View only. Ask the person at the Mac to allow control.") }
        return .padAndKeyRow(enabled: live)
    }

    /// Desktop Options' Touch section: the pad is always a trackpad, so the choice waits, untouched, until laptop ends.
    static func showsTouchSection(laptop: Bool) -> Bool { !laptop }

    /// The nav bar's Keyboard toggle: in laptop mode the key row's pinned key replaces it; View Only has none (D-20).
    static func showsToolbarKeyboardToggle(laptop: Bool, viewOnly: Bool) -> Bool { !laptop && !viewOnly }
}

/// Laptop mode's lower region for a desktop below the pad (CONTEXT D-14, UI-SPEC "Laptop mode: desktop"): the key row,
/// pinned to the bottom of the lower region, or a message in place of the pad and key row. DuoSurfaceLayout
/// bottom-anchors it in the container and keeps it on top of the keyboard, so the key row rides on the keyboard, which
/// covers the pad, when it shows (D-15).
struct LaptopDesktopLower: View {
    let input: DesktopKeyInput
    let content: LaptopDesktopChrome.LowerContent
    /// The pad's top down to the lower region's bottom: the message covers the pad and the key row strip.
    let messageHeight: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            switch content {
            case .message(let text):
                Text(text)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .frame(height: messageHeight)
                    .background(Color.black)
                    // Always on black: dark resolves .secondary to a light grey (light mode drew grey on black).
                    .environment(\.colorScheme, .dark)
                    // Opaque and hit: no touch reaches the pad under it (the page's input gate drops them too).
                    .contentShape(Rectangle())
                    .onTapGesture {}
            case .padAndKeyRow(let enabled):
                KeyRowSlot(input: input, enabled: enabled).frame(height: DesktopKeyRow.height)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laptop.lower")
    }
}

/// Hosts the responder's laptop key row as a subview. The input accessory goes away (keyRowHostedDirectly) before the
/// row is added and comes back only after it has left, so one key row shows at a time (as KeyBarSlot, plan 06-05).
private struct KeyRowSlot: UIViewRepresentable {
    let input: DesktopKeyInput
    let enabled: Bool

    func makeUIView(context: Context) -> KeyRowSlotView { KeyRowSlotView(input: input) }

    func updateUIView(_ slot: KeyRowSlotView, context: Context) {
        slot.enabled = enabled
    }

    static func dismantleUIView(_ slot: KeyRowSlotView, coordinator: ()) {
        slot.release()
    }
}

final class KeyRowSlotView: UIView {
    private let input: DesktopKeyInput
    /// Disabled while the picture is not live; follows rights changes and reconnects.
    var enabled = true {
        didSet { if input.laptopKeyRow.superview === self { input.laptopKeyRow.setKeysEnabled(enabled) } }
    }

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
            row.setKeysEnabled(enabled)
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
