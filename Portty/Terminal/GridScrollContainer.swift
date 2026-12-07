import PorttyKit
import SwiftTerm
import UIKit

/// Keeps the terminal at exactly the Mac's grid and lets the user pan across it. The terminal view derives its own
/// grid from its frame, so the frame is set to the host grid in points (plus 1 pt so rounding never loses a column)
/// and nothing else ever sizes the emulator. One finger pans sideways (this scroll view only scrolls horizontally;
/// SwiftTerm keeps one-finger vertical drags for scrollback and program scroll), except in a mouse-reporting program,
/// where one finger belongs to the program (A7, device spike). Two fingers always pan both axes: the only sideways pan
/// in those programs and the only way to reach the top rows of a grid taller than the screen. A pinch scales the view
/// live once the spread clearly changes and reports the final font size once, when it ends.
final class GridScrollContainer: UIScrollView {
    let terminalView: TerminalView
    private(set) var hostGrid: GridSize?

    /// The font size a pinch would commit right now, or nil when the pinch ended or was cancelled.
    var onPinchProgress: ((Int?) -> Void)?
    /// The committed font size, once per pinch.
    var onPinchEnded: ((Int) -> Void)?

    /// While true, output and layout passes keep the cursor in view: the lowest rows that hold it and column 0 when it
    /// fits (F3). A pan pauses it; the next user input, Jump to Bottom, keyboard show and rotation resume it.
    private(set) var autoFollow = true

    /// The program asked for mouse reports: one-finger drags go to it, so the one-finger sideways pan is off and taps
    /// show a highlight where the click landed.
    var mouseReportingActive = false {
        didSet { panGestureRecognizer.isEnabled = !mouseReportingActive }
    }

    /// The tap highlight on screen, if any.
    private(set) weak var tapHighlight: UIView?

    private let arbiter = GestureArbiter()
    private var pinchStartSize = FitMaths.defaultFontSize
    /// The pinch passed the dead band at least once; until then it is a two-finger pan, not a zoom.
    private var pinchEngaged = false
    /// The finger spread must change this much (or the font two whole points) before a pinch counts as a zoom.
    static let pinchDeadBand = 0.1
    private var lastBoundsSize = CGSize.zero
    /// The terminal was first responder when the container left its window (a Duo fold rebuilds the screen).
    private var focusOnReattach = false

    init(terminalView: TerminalView) {
        self.terminalView = terminalView
        super.init(frame: .zero)
        backgroundColor = terminalView.nativeBackgroundColor
        isDirectionalLockEnabled = true
        alwaysBounceVertical = false
        contentInsetAdjustmentBehavior = .never
        addSubview(terminalView)

        // The built-in pan is the one-finger sideways pan; two fingers belong to the recognizer below.
        panGestureRecognizer.maximumNumberOfTouches = 1
        panGestureRecognizer.addTarget(self, action: #selector(oneFingerPanChanged(_:)))
        // Two fingers belong to this container (device finding 2): SwiftTerm's own scroll pan took two-finger drags as
        // vertical scrollback, so the two-finger pan never ran. SwiftTerm only ever changes its minimum touch count.
        terminalView.panGestureRecognizer.maximumNumberOfTouches = 1

        let twoFinger = UIPanGestureRecognizer(target: self, action: #selector(twoFingerPan(_:)))
        twoFinger.minimumNumberOfTouches = 2
        twoFinger.delegate = arbiter
        addGestureRecognizer(twoFinger)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        pinch.delegate = arbiter
        addGestureRecognizer(pinch)
        arbiter.pair = (twoFinger, pinch)

        // Watches taps without taking them from SwiftTerm, which sends the click to the program.
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesEnded = false
        tap.delegate = arbiter
        addGestureRecognizer(tap)
        arbiter.observer = tap

        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillShow), name: UIResponder.keyboardWillShowNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Window moves

    /// Fed every terminal focus change. UIKit resigns a focused terminal just before an ancestor leaves the window (a
    /// Duo fold rebuilds the screen), so only a resign that leaves the container in its window is the user hiding it.
    func terminalFocusChanged(_ focused: Bool) {
        if focused {
            focusOnReattach = true
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, window != nil, !terminalView.isFirstResponder else { return }
            focusOnReattach = false
        }
    }

    /// Next run loop: becoming first responder inside SwiftUI's update hung the app (debug terminal-resign-hang).
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, focusOnReattach, !terminalView.isFirstResponder else { return }
        focusOnReattach = false
        DispatchQueue.main.async { [weak self] in
            guard let self, window != nil else { return }
            _ = terminalView.becomeFirstResponder()
        }
    }

    // MARK: Geometry

    /// One cell in points: the terminal's own optimal frame divided by its current grid, so it holds for any grid.
    var cellSize: CellSize {
        let optimal = terminalView.getOptimalFrameSize().size
        let dimensions = terminalView.terminalDimensions
        return CellSize(
            width: optimal.width / Double(max(dimensions.cols, 1)),
            height: optimal.height / Double(max(dimensions.rows, 1))
        )
    }

    /// Laptop mode (plan 06-05): the height of the stack riding on the keyboard (key bar, controls row, find bar), so
    /// the terminal never sits under it. Viewport only: no grid report, no claim (TERM-05).
    var reservedAboveKeyboard: CGFloat = 0 {
        didSet { if oldValue != reservedAboveKeyboard { setNeedsLayout() } }
    }

    /// The area the user can see: the bounds minus whatever the keyboard and its accessory cover.
    var viewportSize: CGSize {
        let guide = keyboardLayoutGuide.layoutFrame
        // Before the guide is laid out (or off screen) its frame is empty and says nothing.
        let top = guide.height > 0 ? guide.minY : nil
        return CGSize(
            width: bounds.width,
            height: Self.viewportHeight(bounds: bounds.height, keyboardTop: top, reserved: reservedAboveKeyboard))
    }

    /// The reserve counts only while the keyboard shows (`keyboardTop` non-nil).
    static func viewportHeight(bounds: CGFloat, keyboardTop: CGFloat?, reserved: CGFloat) -> CGFloat {
        guard let keyboardTop else { return bounds }
        return max(0, min(bounds, keyboardTop - reserved))
    }

    /// The terminal's top edge in this view's content space. Read through `center`, which a pinch transform leaves alone.
    private var terminalOriginY: Double {
        terminalView.center.y - terminalView.bounds.height / 2
    }

    private func place(originY: Double) {
        let size = terminalView.bounds.size
        terminalView.center = CGPoint(x: size.width / 2, y: originY + size.height / 2)
    }

    /// Sizes the terminal to `grid`. Synchronous: the emulator must be at the host grid before any replay is fed.
    func applyHostGrid(_ grid: GridSize) {
        hostGrid = grid
        let cell = cellSize
        terminalView.bounds.size = CGSize(
            width: Double(grid.cols) * cell.width + 1,
            height: Double(grid.rows) * cell.height + 1
        )
        terminalView.layoutIfNeeded()
        // Start bottom anchored, where a holding view stays; a following one goes where the cursor puts it below.
        place(originY: min(0, viewportSize.height - terminalView.bounds.height))
        layoutTerminal()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastBoundsSize {
            // Rotation and window resizes only move the viewport, never the grid.
            if lastBoundsSize != .zero { autoFollow = true }
            lastBoundsSize = bounds.size
        }
        layoutTerminal()
    }

    /// Fits the content to the grid and, while following, keeps the cursor row and column visible.
    private func layoutTerminal() {
        let size = terminalView.bounds.size
        let viewport = viewportSize
        contentSize = CGSize(width: size.width, height: bounds.height)

        var originY = min(0, max(viewport.height - size.height, terminalOriginY))
        if size.height <= viewport.height { originY = 0 }
        guard hostGrid != nil else {
            place(originY: originY)
            return
        }
        let snapshot = terminalView.terminalStateSnapshot()
        resyncTerminalScroll(yDisp: snapshot.viewportRow)
        // Scrolled back in SwiftTerm's scrollback, the rows on display are history, not the live screen the cursor
        // row counts in, so the view holds like after a pan (F3). Typing and Jump to Bottom bring SwiftTerm back.
        let scrolledBack = terminalView.canScroll && terminalView.scrollPosition < 1
        guard autoFollow, !scrolledBack else {
            place(originY: originY)
            return
        }
        // F3: where the view sits depends on the cursor alone (FitMaths), never on where it was, so it comes back
        // to the grid's top after a clear and to column 0 after a long line.
        let cursor = snapshot.cursor
        let cell = cellSize
        place(originY: FitMaths.verticalOffset(
            gridHeight: size.height, viewportHeight: viewport.height, cursorRow: cursor.row, cellHeight: cell.height))
        let x = FitMaths.horizontalOffset(
            gridWidth: size.width, viewportWidth: viewport.width, cursorCol: cursor.col, cellWidth: cell.width)
        if x != contentOffset.x { contentOffset.x = x }
    }

    /// SwiftTerm paints the rows from its own scroll offset down and moves that offset to `yDisp` only after a line
    /// scrolls or the buffer switches. `clear` trims the scrollback (ED3) without either, so when its bytes land in a
    /// later frame than the last scroll the offset stays thousands of rows past the screen and the shell view is
    /// blank until output scrolls (F3; vim switches buffers, so it drew). shortcut: works around SwiftTerm 1.99.4;
    /// drop it once SwiftTerm resyncs after ED3 and RIS.
    private func resyncTerminalScroll(yDisp: Int) {
        let cell = cellSize.height
        let target = min(Double(yDisp) * cell, max(0, terminalView.contentSize.height - terminalView.bounds.height))
        // Within a row is SwiftTerm's own lag or a finger's partial row; a drag owns the offset.
        guard abs(terminalView.contentOffset.y - target) >= cell, !terminalView.isTracking, !terminalView.isDecelerating
        else { return }
        terminalView.contentOffset.y = target
    }

    // MARK: Following

    /// Call after output is fed. Coalesced into the next layout pass so a burst of frames costs one cursor read.
    func outputDidArrive() {
        setNeedsLayout()
    }

    /// Always lays out again: after a scroll back autoFollow is still on, and Jump to Bottom must move the view now.
    func resumeAutoFollow() {
        autoFollow = true
        setNeedsLayout()
    }

    @objc func keyboardWillShow() {
        resumeAutoFollow()
        setNeedsLayout()
    }

    // MARK: Gestures

    @objc private func oneFingerPanChanged(_ pan: UIPanGestureRecognizer) {
        if pan.state == .began { autoFollow = false }
    }

    @objc private func twoFingerPan(_ pan: UIPanGestureRecognizer) {
        guard pan.state == .began || pan.state == .changed else { return }
        panByTwoFingers(pan.translation(in: self))
        pan.setTranslation(.zero, in: self)
    }

    /// Moves the view over the grid by a finger translation: sideways, and up and down for a grid taller than the screen.
    func panByTwoFingers(_ delta: CGPoint) {
        autoFollow = false
        let size = terminalView.bounds.size
        let viewport = viewportSize
        let maxX = max(0, size.width - viewport.width)
        contentOffset.x = min(maxX, max(0, contentOffset.x - delta.x))
        if size.height > viewport.height {
            place(originY: min(0, max(viewport.height - size.height, terminalOriginY + delta.y)))
        }
    }

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        handlePinch(pinch.state, scale: pinch.scale)
    }

    func handlePinch(_ state: UIGestureRecognizer.State, scale: CGFloat) {
        switch state {
        case .began:
            pinchStartSize = Int(terminalView.font.pointSize.rounded())
            pinchEngaged = false
        case .changed:
            let size = FitMaths.pinchFontSize(start: pinchStartSize, scale: scale)
            // A two-finger pan also moves the fingers apart a little; that is not a zoom (device finding 1, WR-02).
            pinchEngaged = pinchEngaged || abs(scale - 1) >= Self.pinchDeadBand || abs(size - pinchStartSize) >= 2
            guard pinchEngaged else { return }
            // Live feedback by transform only: no font change, no reflow until the pinch ends.
            terminalView.transform = CGAffineTransform(scaleX: scale, y: scale)
            onPinchProgress?(size)
        case .ended:
            terminalView.transform = .identity
            guard pinchEngaged else {
                onPinchProgress?(nil)
                return
            }
            // The model claims only when this differs from the size in use.
            onPinchEnded?(FitMaths.pinchFontSize(start: pinchStartSize, scale: scale))
        case .cancelled, .failed:
            terminalView.transform = .identity
            onPinchProgress?(nil)
        default:
            break
        }
    }
}

extension GridScrollContainer {
    @objc fileprivate func tapped(_ tap: UITapGestureRecognizer) {
        showTapFeedback(at: tap.location(in: self))
    }

    /// A 32 pt circle in the theme foreground at 25 % for 150 ms where a tap was sent to the program as a click
    /// (UI-SPEC visible feedback; Phase 1 S4). Nothing when mouse reporting is off: the tap only focuses the terminal.
    func showTapFeedback(at point: CGPoint) {
        guard mouseReportingActive else { return }
        tapHighlight?.removeFromSuperview()
        let dot = UIView(frame: CGRect(x: 0, y: 0, width: 32, height: 32))
        dot.center = point
        dot.layer.cornerRadius = 16
        dot.backgroundColor = terminalView.nativeForegroundColor.withAlphaComponent(0.25)
        dot.isUserInteractionEnabled = false
        addSubview(dot)
        tapHighlight = dot
        // Held for 150 ms, then a short fade: a fade only, so Reduce Motion needs no other path.
        Task { [weak dot] in
            try? await Task.sleep(for: .milliseconds(150))
            UIView.animate(withDuration: 0.1) { dot?.alpha = 0 }
            try? await Task.sleep(for: .milliseconds(100))
            dot?.removeFromSuperview()
        }
    }
}

/// Lets the container's two-finger pan and pinch run together, and the tap observer run with anything. SwiftTerm's
/// own recognizers keep their default exclusivity.
private final class GestureArbiter: NSObject, UIGestureRecognizerDelegate {
    var pair: (UIGestureRecognizer, UIGestureRecognizer)?
    var observer: UIGestureRecognizer?

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        if gestureRecognizer === observer || other === observer { return true }
        guard let pair else { return false }
        return (gestureRecognizer === pair.0 && other === pair.1) || (gestureRecognizer === pair.1 && other === pair.0)
    }
}
