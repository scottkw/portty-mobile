import PorttyKit
import SwiftTerm
import UIKit

/// Keeps the terminal at exactly the Mac's grid and lets the user pan across it. The terminal view derives its own
/// grid from its frame, so the frame is set to the host grid in points (plus 1 pt so rounding never loses a column)
/// and nothing else ever sizes the emulator. The outer scroll view only scrolls sideways; SwiftTerm keeps one-finger
/// vertical drags for scrollback and program scroll.
final class GridScrollContainer: UIScrollView {
    let terminalView: TerminalView
    private(set) var hostGrid: GridSize?

    init(terminalView: TerminalView) {
        self.terminalView = terminalView
        super.init(frame: .zero)
        backgroundColor = terminalView.nativeBackgroundColor
        isDirectionalLockEnabled = true
        alwaysBounceVertical = false
        contentInsetAdjustmentBehavior = .never
        addSubview(terminalView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// One cell in points: the terminal's own optimal frame divided by its current grid, so it holds for any grid.
    var cellSize: CellSize {
        let optimal = terminalView.getOptimalFrameSize().size
        let dimensions = terminalView.terminalDimensions
        return CellSize(
            width: optimal.width / Double(max(dimensions.cols, 1)),
            height: optimal.height / Double(max(dimensions.rows, 1))
        )
    }

    /// Sizes the terminal to `grid`. Synchronous: the emulator must be at the host grid before any replay is fed.
    func applyHostGrid(_ grid: GridSize) {
        hostGrid = grid
        let cell = cellSize
        terminalView.frame.size = CGSize(
            width: Double(grid.cols) * cell.width + 1,
            height: Double(grid.rows) * cell.height + 1
        )
        terminalView.layoutIfNeeded()
        positionTerminal()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Rotation and keyboard only move the viewport, never the grid.
        positionTerminal()
    }

    /// Top-leading when the grid fits, bottom rows in view when it is taller than the viewport.
    private func positionTerminal() {
        let size = terminalView.frame.size
        contentSize = CGSize(width: size.width, height: bounds.height)
        terminalView.frame.origin = CGPoint(x: 0, y: min(0, bounds.height - size.height))
    }
}
