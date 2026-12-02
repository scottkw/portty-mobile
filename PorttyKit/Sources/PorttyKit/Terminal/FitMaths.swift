import Foundation

/// A terminal grid in character cells.
public struct GridSize: Sendable, Equatable {
    public let cols: Int
    public let rows: Int

    public init(cols: Int, rows: Int) {
        self.cols = cols
        self.rows = rows
    }
}

/// One character cell in points.
public struct CellSize: Sendable, Equatable {
    public let width: Double
    public let height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

/// Pure fit, pinch and anchoring maths for the terminal view. No UI types: the app target feeds it points.
public enum FitMaths {
    /// The one source of truth for terminal font-size bounds (UI-SPEC: 8 to 32 pt).
    public static let fontSizeRange = 8...32
    public static let defaultFontSize = 14
    /// The Mac clamps every reported or claimed size to these (internal/relay/hub.go MinGridCols..MaxGridRows).
    public static let colsRange = 20...500
    public static let rowsRange = 5...200

    /// Whole cells that fit the viewport, clamped to what the Mac accepts.
    public static func fit(viewportWidth: Double, viewportHeight: Double, cell: CellSize) -> GridSize {
        GridSize(
            cols: clamp(Int((viewportWidth / cell.width).rounded(.down)), to: colsRange),
            rows: clamp(Int((viewportHeight / cell.height).rounded(.down)), to: rowsRange)
        )
    }

    /// Final whole-point font size of a pinch (frontend/src/lib/pinchZoom.ts: size0 x d / d0, rounded, clamped).
    public static func pinchFontSize(start: Int, scale: Double) -> Int {
        clamp(Int((Double(start) * scale).rounded()), to: fontSizeRange)
    }

    /// Where the terminal's top edge sits in the viewport, in `viewportHeight - gridHeight ... 0`: the lowest rows
    /// that still hold `cursorRow`, so the cursor row sits at the bottom edge, or the grid's top when it fits there
    /// (after a clear). A function of the cursor alone, so the view moves back when the cursor does (F3).
    public static func verticalOffset(gridHeight: Double, viewportHeight: Double, cursorRow: Int, cellHeight: Double) -> Double {
        guard gridHeight > viewportHeight else { return 0 }
        let bottom = Double(cursorRow + 1) * cellHeight
        return min(0, max(viewportHeight - gridHeight, viewportHeight - bottom))
    }

    /// The content offset of a sideways pan, in `0 ... gridWidth - viewportWidth`: column 0 while `cursorCol` fits
    /// in the visible width, else just far enough to show it at the right edge (F3).
    public static func horizontalOffset(gridWidth: Double, viewportWidth: Double, cursorCol: Int, cellWidth: Double) -> Double {
        let right = Double(cursorCol + 1) * cellWidth
        return min(max(0, gridWidth - viewportWidth), max(0, right - viewportWidth))
    }

    private static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(range.upperBound, max(range.lowerBound, value))
    }
}
