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

    /// Where the terminal's top edge sits in the viewport, in `viewportHeight - gridHeight ... 0`. Starts from
    /// `current` (pass the bottom-anchored value first) and moves only as far as needed to show `cursorRow`.
    public static func verticalOffset(
        gridHeight: Double, viewportHeight: Double, cursorRow: Int, cellHeight: Double, current: Double
    ) -> Double {
        guard gridHeight > viewportHeight else { return 0 }
        let top = Double(cursorRow) * cellHeight
        let bottom = top + cellHeight
        var offset = current
        if top < -offset { offset = -top }
        if bottom > -offset + viewportHeight { offset = viewportHeight - bottom }
        return min(0, max(viewportHeight - gridHeight, offset))
    }

    /// The content offset of a sideways pan, in `0 ... gridWidth - viewportWidth`, moved only as far as needed to
    /// show `cursorCol`.
    public static func horizontalOffset(
        gridWidth: Double, viewportWidth: Double, cursorCol: Int, cellWidth: Double, current: Double
    ) -> Double {
        let left = Double(cursorCol) * cellWidth
        let right = left + cellWidth
        var offset = current
        if left < offset { offset = left }
        if right > offset + viewportWidth { offset = right - viewportWidth }
        return min(max(0, gridWidth - viewportWidth), max(0, offset))
    }

    private static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(range.upperBound, max(range.lowerBound, value))
    }
}
