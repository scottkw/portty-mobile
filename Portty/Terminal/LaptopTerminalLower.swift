import SwiftUI
import UIKit

/// Laptop mode's lower region for a terminal (CONTEXT D-12, D-13; UI-SPEC "Laptop mode: terminal"), top to bottom: the
/// find bar while open, the controls row (Find in Scrollback, Show/Hide Keyboard, Terminal Options) and the key bar.
/// DuoSurfaceLayout anchors it to the bottom of the lower region and keeps it on top of the keyboard.
struct LaptopTerminalLower<Find: View, Controls: View>: View {
    let terminal: PorttyTerminalView
    /// False while read-only: no key bar (TERM-09).
    let showsKeyBar: Bool
    /// False while the keyboard leaves under 52 points between the fold band and the key bar (the row's controls are
    /// then back in the nav bar).
    let showsRow: Bool
    let background: Color
    @ViewBuilder let find: () -> Find
    @ViewBuilder let controls: () -> Controls

    static var rowHeight: CGFloat { KeyBar.height }

    var body: some View {
        VStack(spacing: 0) {
            find()
            if showsRow {
                HStack(spacing: 8) { controls() }
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.rowHeight)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("laptop.controls")
            }
            if showsKeyBar {
                KeyBarSlot(terminal: terminal).frame(height: KeyBar.height)
            }
        }
        .background(background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laptop.lower")
    }
}

/// Hosts the terminal's laptop KeyBar as a subview. The input accessory goes away (keyBarHostedDirectly) before this bar
/// is added and comes back only after it has left, so one key bar shows at a time (T-06-15).
private struct KeyBarSlot: UIViewRepresentable {
    let terminal: PorttyTerminalView

    func makeUIView(context: Context) -> KeyBarSlotView { KeyBarSlotView(terminal: terminal) }

    func updateUIView(_ slot: KeyBarSlotView, context: Context) {}

    static func dismantleUIView(_ slot: KeyBarSlotView, coordinator: ()) {
        slot.release()
    }
}

final class KeyBarSlotView: UIView {
    private let terminal: PorttyTerminalView

    init(terminal: PorttyTerminalView) {
        self.terminal = terminal
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Next turn, like TerminalSlot: reloading the input views inside SwiftUI's update can re-enter it through the
    /// keyboard change (debug terminal-resign-hang).
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, window != nil, let bar = terminal.laptopKeyBar, bar.superview !== self else { return }
            terminal.keyBarHostedDirectly = true
            bar.removeFromSuperview()
            addSubview(bar)
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let bar = terminal.laptopKeyBar, bar.superview === self { bar.frame = bounds }
    }

    func release() {
        guard let bar = terminal.laptopKeyBar, bar.superview === self else { return }
        bar.removeFromSuperview()
        // A slot that replaced this one may already hold the bar by then.
        DispatchQueue.main.async { [terminal] in if bar.superview == nil { terminal.keyBarHostedDirectly = false } }
    }
}
