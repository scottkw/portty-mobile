import PorttyKit
import UIKit

/// The desktop key row's keys, in their fixed order (UI-SPEC Keyboard and key row).
enum DesktopRowKey: CaseIterable {
    case escape, tab, ctrl, opt, cmd, left, up, down, right

    /// The KeyboardEvent code it taps; nil for the one-shot modifiers.
    var code: String? {
        switch self {
        case .escape: "Escape"
        case .tab: "Tab"
        case .left: "ArrowLeft"
        case .up: "ArrowUp"
        case .down: "ArrowDown"
        case .right: "ArrowRight"
        case .ctrl, .opt, .cmd: nil
        }
    }

    var modifier: DesktopModifiers? {
        switch self {
        case .ctrl: .ctrl
        case .opt: .opt
        case .cmd: .cmd
        default: nil
        }
    }

    /// Legend, SF Symbol, VoiceOver label and width (UI-SPEC Spacing exceptions, Accessibility).
    var face: (String, String?, String, CGFloat) {
        switch self {
        case .escape: ("Esc", nil, "Escape", 40)
        case .tab: ("Tab", nil, "Tab", 40)
        case .ctrl: ("Ctrl", nil, "Control", 40)
        case .opt: ("Opt", nil, "Option", 40)
        case .cmd: ("Cmd", nil, "Command", 40)
        case .left: ("", "arrow.left", "Left Arrow", 36)
        case .up: ("", "arrow.up", "Up Arrow", 36)
        case .down: ("", "arrow.down", "Down Arrow", 36)
        case .right: ("", "arrow.right", "Right Arrow", 36)
        }
    }
}

/// The soft keyboard's accessory row (UI-SPEC Keyboard and key row): Esc, Tab, one-shot Ctrl, Opt and Cmd, the arrows
/// and Send Keys in a horizontally scrolling row, plus the pinned Hide Keyboard key. Laid out like the terminal's KeyBar,
/// with its KeyButton look and 100 ms pressed fill, on its own dark bar over the black stage.
final class DesktopKeyRow: UIInputView {
    static let height: CGFloat = 52

    private weak var input: DesktopKeyInput?
    /// Light impact per key press, selection when Ctrl, Opt or Cmd arms or disarms (CONTEXT D-22).
    private let haptics: any HapticSink
    let scrollView = UIScrollView()
    private var keys: [(DesktopRowKey, KeyButton)] = []
    let sendKeysButton = KeyButton(key: nil, face: ("", "command.square", "Send Keys", 44))
    let hideButton = KeyButton(key: nil)
    /// Laptop mode's row (plan 06-07): the pinned key shows and hides the keyboard, the only keyboard control there.
    let laptop: Bool

    init(input: DesktopKeyInput, haptics: any HapticSink, laptop: Bool = false) {
        self.input = input
        self.haptics = haptics
        self.laptop = laptop
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: Self.height), inputViewStyle: .default)
        autoresizingMask = .flexibleWidth
        // The iOS 26 keyboard material does not reach behind an accessory, so a .keyboard row was clear over the black
        // stage with label-coloured (black in light mode) legends: invisible. Dark traits and an opaque bar, like KeyBar.
        overrideUserInterfaceStyle = .dark
        backgroundColor = .secondarySystemBackground
        // Legends cap at xxxLarge so the bar keeps 52 pt; the keys carry full VoiceOver labels.
        maximumContentSizeCategory = .extraExtraExtraLarge

        scrollView.showsHorizontalScrollIndicator = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 4
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        addSubview(scrollView)

        for key in DesktopRowKey.allCases {
            let button = KeyButton(key: nil, face: key.face)
            button.accessibilityIdentifier = "desktop.keyrow.\(key)"
            button.addTarget(self, action: #selector(keyTapped(_:)), for: .touchUpInside)
            stack.addArrangedSubview(button)
            keys.append((key, button))
        }
        sendKeysButton.accessibilityIdentifier = "desktop.keyrow.sendKeys"
        // Built on each open, so the items follow the current availability.
        sendKeysButton.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak input] completion in completion(Self.sendKeysMenu(input?.model)) },
        ])
        sendKeysButton.showsMenuAsPrimaryAction = true
        stack.addArrangedSubview(sendKeysButton)
        hideButton.addTarget(self, action: #selector(hideKeyboard), for: .touchUpInside)
        // The toolbar's keyboard toggle has the same label; UI tests tell them apart by this.
        hideButton.accessibilityIdentifier = "desktop.keyrow.hide"
        hideButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hideButton)
        if laptop { refreshKeyboard(up: false) }

        let content = scrollView.contentLayoutGuide
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollView.trailingAnchor.constraint(equalTo: hideButton.leadingAnchor, constant: -4),
            hideButton.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -4),
            hideButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -4),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -4),
            stack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor, constant: -8),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func button(for key: DesktopRowKey) -> KeyButton {
        keys.first { $0.0 == key }!.1
    }

    /// The scrolling keys in order, Send Keys last (the Hide key is pinned outside them).
    var rowButtons: [KeyButton] { keys.map(\.1) + [sendKeysButton] }

    /// The armed fill follows the responder's one-shot state.
    func refreshArmed(_ state: DesktopModifierState) {
        for (key, button) in keys {
            if let modifier = key.modifier { button.isArmed = state.armed.contains(modifier) }
        }
    }

    /// The Send Keys key's menu items, built each time it opens from the model's current state.
    static func sendKeysMenu(_ model: DesktopSessionModel?) -> [UIMenuElement] {
        guard let model, let state = model.sendKeys else { return [] }
        func action(_ chord: SendKeysChord) -> UIAction {
            let off = model.isOff(chord)
            let item = UIAction(title: chord.title, attributes: state.enabled && !off ? [] : .disabled) { [weak model] _ in
                model?.sendKeys(chord)
            }
            item.subtitle = off ? SendKeysChord.offCaption : chord.subtitle
            return item
        }
        var sections: [UIMenuElement] = [
            UIMenu(options: .displayInline, children: SendKeysChord.allCases.filter { $0 != .lockScreen }.map(action)),
        ]
        // Inline menus draw the divider before Lock Screen...; a guest gets neither.
        if model.offersLockScreen { sections.append(UIMenu(options: .displayInline, children: [action(.lockScreen)])) }
        if let caption = state.caption {
            sections.append(UIMenu(options: .displayInline, children: [UIAction(title: caption, attributes: .disabled) { _ in }]))
        }
        return sections
    }

    @objc private func keyTapped(_ sender: KeyButton) {
        guard let key = keys.first(where: { $0.1 === sender })?.0 else { return }
        if key.modifier != nil { haptics.selection() } else { haptics.impact() }
        if let modifier = key.modifier { input?.toggle(modifier) } else if let code = key.code { input?.tap(code) }
    }

    @objc private func hideKeyboard() {
        haptics.impact()
        guard laptop else { _ = input?.resignFirstResponder(); return }
        input?.show(input?.isFirstResponder != true)
    }

    /// Laptop mode's pinned key: Show Keyboard while hidden, Hide Keyboard while shown (UI-SPEC U-05).
    func refreshKeyboard(up: Bool) {
        guard laptop else { return }
        let glyph = DesktopToolbar.keyboardGlyph(up: up)
        let config = UIImage.SymbolConfiguration(textStyle: .footnote).applying(UIImage.SymbolConfiguration(weight: .semibold))
        hideButton.setImage(UIImage(systemName: glyph.symbol, withConfiguration: config), for: .normal)
        hideButton.accessibilityLabel = glyph.label
    }

    /// Laptop mode while the picture is not live: the keys are disabled; the pinned keyboard key sends nothing to the
    /// Mac, so it stays usable (a keyboard left up can still be put away).
    func setKeysEnabled(_ on: Bool) {
        for button in rowButtons {
            button.isEnabled = on
            button.alpha = on ? 1 : 0.35
        }
    }
}
