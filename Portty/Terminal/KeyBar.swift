import PorttyKit
import UIKit

/// The terminal's key bar (UI-SPEC "Key bar"): Esc, Tab, one-shot Ctrl, Opt and Shift, the arrows and |, in a
/// horizontally scrolling row, plus a pinned Hide Keyboard control at the trailing edge. It replaces SwiftTerm's
/// `TerminalAccessory`, whose keyboard icon opened an F-key panel instead of hiding the keyboard (device finding 4).
final class KeyBar: UIInputView {
    static let height: CGFloat = 52

    private weak var terminalView: PorttyTerminalView?
    private let haptics: any HapticSink
    private(set) var keyButtons: [KeyButton] = []
    let hideButton = KeyButton(key: nil)

    init(terminalView: PorttyTerminalView, haptics: any HapticSink) {
        self.terminalView = terminalView
        self.haptics = haptics
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: Self.height), inputViewStyle: .default)
        autoresizingMask = .flexibleWidth
        // Keeps the 52 pt bar at the largest accessibility sizes; the keys carry full VoiceOver labels.
        maximumContentSizeCategory = .extraExtraExtraLarge

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 4
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        addSubview(scroll)

        for key in KeyBarKey.allCases {
            let button = KeyButton(key: key)
            // The iPad keyboard has its own Tab and arrow keys with the same labels; UI tests use these.
            button.accessibilityIdentifier = "keybar.\(key)"
            button.addTarget(self, action: #selector(keyTapped(_:)), for: .touchUpInside)
            stack.addArrangedSubview(button)
            keyButtons.append(button)
        }
        hideButton.addTarget(self, action: #selector(hideKeyboard), for: .touchUpInside)
        // The toolbar's keyboard toggle has the same label; UI tests tell them apart by this.
        hideButton.accessibilityIdentifier = "keybar.hide"
        hideButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hideButton)

        let content = scroll.contentLayoutGuide
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.trailingAnchor.constraint(equalTo: hideButton.leadingAnchor, constant: -4),
            hideButton.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -4),
            hideButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -4),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -4),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor, constant: -8),
        ])

        // Chained: a terminal has two bars, the input accessory and laptop mode's (plan 06-05).
        let previous = terminalView.onModifiersChanged
        terminalView.onModifiersChanged = { [weak self] in
            previous?()
            self?.refreshArmed()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func button(for key: KeyBarKey) -> KeyButton? {
        keyButtons.first { $0.key == key }
    }

    /// Bar = terminal background blended 10 % toward the foreground; keys = foreground at 12 % (UI-SPEC colour).
    func apply(background: UIColor, foreground: UIColor) {
        backgroundColor = Self.blend(background, foreground, 0.1)
        for button in keyButtons + [hideButton] { button.foreground = foreground }
    }

    @objc private func keyTapped(_ sender: KeyButton) {
        guard let key = sender.key else { return }
        if key.modifier != nil { haptics.selection() } else { haptics.impact() }
        terminalView?.press(key)
    }

    @objc private func hideKeyboard() {
        haptics.impact()
        _ = terminalView?.resignFirstResponder()
    }

    private func refreshArmed() {
        let armed = terminalView?.modifiers.armed ?? []
        for button in keyButtons {
            if let modifier = button.key?.modifier { button.isArmed = armed.contains(modifier) }
        }
    }

    private static func blend(_ a: UIColor, _ b: UIColor, _ t: CGFloat) -> UIColor {
        var (ar, ag, ab, aa): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        var (br, bg, bb, ba): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        a.getRed(&ar, green: &ag, blue: &ab, alpha: &aa)
        b.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        return UIColor(red: ar + (br - ar) * t, green: ag + (bg - ag) * t, blue: ab + (bb - ab) * t, alpha: aa + (ba - aa) * t)
    }
}

/// One key: a pressed fill for at least 100 ms on every tap, and the tint fill with a white legend while armed.
final class KeyButton: UIButton {
    static let minimumPressedDuration: CFTimeInterval = 0.1

    /// nil for the Hide Keyboard control.
    let key: KeyBarKey?
    var foreground = UIColor.label { didSet { refresh() } }
    var isArmed = false { didSet { refresh() } }
    private(set) var showsPressed = false { didSet { refresh() } }
    private var pressedAt: CFTimeInterval = 0

    convenience init(key: KeyBarKey?) {
        self.init(key: key, face: Self.face(key))
    }

    /// A key with its own face (legend, SF Symbol, VoiceOver label, width): the desktop key row's keys (key nil).
    init(key: KeyBarKey?, face: (String, String?, String, CGFloat)) {
        self.key = key
        super.init(frame: .zero)
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous
        let (legend, symbol, label, width) = face
        if let symbol {
            let config = UIImage.SymbolConfiguration(textStyle: .footnote).applying(UIImage.SymbolConfiguration(weight: .semibold))
            setImage(UIImage(systemName: symbol, withConfiguration: config), for: .normal)
        } else {
            setTitle(legend, for: .normal)
            titleLabel?.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 13, weight: .semibold))
            titleLabel?.adjustsFontForContentSizeCategory = true
        }
        accessibilityLabel = label
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: 44),
        ])
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            if isHighlighted {
                pressedAt = CACurrentMediaTime()
                showsPressed = true
            } else {
                let remaining = max(0, Self.minimumPressedDuration - (CACurrentMediaTime() - pressedAt))
                DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { [weak self] in
                    guard let self, !self.isHighlighted else { return }
                    self.showsPressed = false
                }
            }
        }
    }

    private func refresh() {
        let legend = isArmed ? UIColor.white : foreground
        // The inherited accent, not `.tintColor`: that resolves against this button's own tint, set to the legend
        // below, so an armed key drew white on white.
        let fill: UIColor = isArmed ? (superview?.tintColor ?? .systemBlue) : foreground.withAlphaComponent(0.12)
        backgroundColor = showsPressed ? (isArmed ? fill.withAlphaComponent(0.7) : foreground.withAlphaComponent(0.3)) : fill
        setTitleColor(legend, for: .normal)
        tintColor = legend
        accessibilityValue = isArmed ? "armed" : nil
        if isArmed { accessibilityTraits.insert(.selected) } else { accessibilityTraits.remove(.selected) }
    }

    /// Legend, SF Symbol, VoiceOver label and width (UI-SPEC spacing exceptions and accessibility labels).
    private static func face(_ key: KeyBarKey?) -> (String, String?, String, CGFloat) {
        switch key {
        case .escape: ("Esc", nil, "Escape", 40)
        case .tab: ("Tab", nil, "Tab", 40)
        case .ctrl: ("Ctrl", nil, "Control", 40)
        case .opt: ("Opt", nil, "Option", 40)
        case .shift: ("Shift", nil, "Shift", 48)
        case .left: ("", "arrow.left", "Left Arrow", 36)
        case .up: ("", "arrow.up", "Up Arrow", 36)
        case .down: ("", "arrow.down", "Down Arrow", 36)
        case .right: ("", "arrow.right", "Right Arrow", 36)
        case .pipe: ("|", nil, "Vertical Bar", 36)
        case nil: ("", "keyboard.chevron.compact.down", "Hide Keyboard", 44)
        }
    }
}
