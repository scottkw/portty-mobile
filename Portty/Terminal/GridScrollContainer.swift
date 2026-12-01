import PorttyKit
import SwiftTerm
import UIKit

/// Keeps the terminal at exactly the Mac's grid and lets the user pan across it. The terminal view derives its own
/// grid from its frame, so the frame is set to the host grid in points (plus 1 pt so rounding never loses a column)
/// and nothing else ever sizes the emulator. One finger pans sideways (this scroll view only scrolls horizontally;
/// SwiftTerm keeps one-finger vertical drags for scrollback and program scroll). Two fingers pan both axes, which is
/// the only way to reach the top rows of a grid taller than the screen. A pinch scales the view live and reports the
/// final font size once, when it ends.
final class GridScrollContainer: UIScrollView {
    let terminalView: TerminalView
    private(set) var hostGrid: GridSize?

    /// The font size a pinch would commit right now, or nil when the pinch ended or was cancelled.
    var onPinchProgress: ((Int?) -> Void)?
    /// The committed font size, once per pinch.
    var onPinchEnded: ((Int) -> Void)?

    /// While true, output and layout passes keep the bottom rows and the cursor in view. A pan pauses it; the next
    /// user input, keyboard show and rotation resume it.
    private(set) var autoFollow = true

    private let arbiter = GestureArbiter()
    private var pinchStartSize = FitMaths.defaultFontSize
    private var lastBoundsSize = CGSize.zero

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

        let twoFinger = UIPanGestureRecognizer(target: self, action: #selector(twoFingerPan(_:)))
        twoFinger.minimumNumberOfTouches = 2
        twoFinger.delegate = arbiter
        addGestureRecognizer(twoFinger)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        pinch.delegate = arbiter
        addGestureRecognizer(pinch)
        arbiter.pair = (twoFinger, pinch)

        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillShow), name: UIResponder.keyboardWillShowNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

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

    /// The area the user can see: the bounds minus whatever the keyboard and its accessory cover.
    var viewportSize: CGSize {
        var height = bounds.height
        let guide = keyboardLayoutGuide.layoutFrame
        // Before the guide is laid out (or off screen) its frame is empty and says nothing.
        if guide.height > 0 { height = min(height, guide.minY) }
        return CGSize(width: bounds.width, height: height)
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
        // Start bottom anchored; the cursor pass below only moves it as far as the cursor needs.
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
        guard autoFollow, hostGrid != nil else {
            place(originY: originY)
            return
        }
        let cursor = terminalView.terminalStateSnapshot().cursor
        let cell = cellSize
        originY = FitMaths.verticalOffset(
            gridHeight: size.height, viewportHeight: viewport.height, cursorRow: cursor.row,
            cellHeight: cell.height, current: originY)
        place(originY: originY)
        let x = FitMaths.horizontalOffset(
            gridWidth: size.width, viewportWidth: viewport.width, cursorCol: cursor.col,
            cellWidth: cell.width, current: contentOffset.x)
        if x != contentOffset.x { contentOffset.x = x }
    }

    // MARK: Following

    /// Call after output is fed. Coalesced into the next layout pass so a burst of frames costs one cursor read.
    func outputDidArrive() {
        setNeedsLayout()
    }

    func resumeAutoFollow() {
        guard !autoFollow else { return }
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
        autoFollow = false
        let delta = pan.translation(in: self)
        pan.setTranslation(.zero, in: self)
        let size = terminalView.bounds.size
        let viewport = viewportSize
        let maxX = max(0, size.width - viewport.width)
        contentOffset.x = min(maxX, max(0, contentOffset.x - delta.x))
        if size.height > viewport.height {
            place(originY: min(0, max(viewport.height - size.height, terminalOriginY + delta.y)))
        }
    }

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        switch pinch.state {
        case .began:
            pinchStartSize = Int(terminalView.font.pointSize.rounded())
        case .changed:
            // Live feedback by transform only: no font change, no reflow until the pinch ends.
            terminalView.transform = CGAffineTransform(scaleX: pinch.scale, y: pinch.scale)
            onPinchProgress?(FitMaths.pinchFontSize(start: pinchStartSize, scale: pinch.scale))
        case .ended:
            terminalView.transform = .identity
            onPinchEnded?(FitMaths.pinchFontSize(start: pinchStartSize, scale: pinch.scale))
        case .cancelled, .failed:
            terminalView.transform = .identity
            onPinchProgress?(nil)
        default:
            break
        }
    }
}

/// Lets the container's two-finger pan and pinch run together and nothing else: SwiftTerm's own recognizers keep
/// their default exclusivity.
private final class GestureArbiter: NSObject, UIGestureRecognizerDelegate {
    var pair: (UIGestureRecognizer, UIGestureRecognizer)?

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        guard let pair else { return false }
        return (gestureRecognizer === pair.0 && other === pair.1) || (gestureRecognizer === pair.1 && other === pair.0)
    }
}
