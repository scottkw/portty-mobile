import Testing
@testable import PorttyKit

// Bounds: Mac internal/relay/hub.go MinGridCols..MaxGridRows (20...500 x 5...200).
// Pinch mapping: frontend/src/lib/pinchZoom.ts (size0 x d / d0, whole points, clamped).

@Suite("FitMathsTests")
struct FitMathsTests {
    private let cell = CellSize(width: 8, height: 17)

    @Test func fitFloorsTheViewportIntoWholeCells() {
        #expect(FitMaths.fit(viewportWidth: 390, viewportHeight: 600, cell: cell) == GridSize(cols: 48, rows: 35))
    }

    @Test func fitClampsToTheMacMinimum() {
        #expect(FitMaths.fit(viewportWidth: 10, viewportHeight: 10, cell: cell) == GridSize(cols: 20, rows: 5))
    }

    @Test func fitClampsToTheMacMaximum() {
        let tiny = CellSize(width: 1, height: 1)
        #expect(FitMaths.fit(viewportWidth: 10000, viewportHeight: 10000, cell: tiny) == GridSize(cols: 500, rows: 200))
    }

    @Test(arguments: [(1.5, 21), (0.1, 8), (10.0, 32), (1.0, 14)])
    func pinchFontSizeRoundsAndClamps(scale: Double, expected: Int) {
        #expect(FitMaths.pinchFontSize(start: 14, scale: scale) == expected)
    }

    /// F3: the lowest rows that hold the cursor row: its bottom edge, or the grid's top after a clear.
    @Test func verticalOffsetShowsTheLowestRowsThatHoldTheCursor() {
        func offset(_ cursorRow: Int) -> Double {
            FitMaths.verticalOffset(gridHeight: 3400, viewportHeight: 600, cursorRow: cursorRow, cellHeight: 17)
        }
        #expect(offset(199) == -2800)
        #expect(offset(100) == 600 - 101 * 17)
        // Rows 0...34 fit in 600 pt (35 x 17 = 595): the grid's top, whatever the view showed before.
        #expect(offset(0) == 0)
        #expect(offset(34) == 0)
        #expect(offset(35) == 600 - 36 * 17)
    }

    @Test func verticalOffsetIsZeroWhenTheGridFits() {
        #expect(FitMaths.verticalOffset(gridHeight: 400, viewportHeight: 600, cursorRow: 20, cellHeight: 17) == 0)
    }

    /// F3: column 0 while the cursor column fits, else the cursor at the right edge.
    @Test func horizontalOffsetPrefersColumnZero() {
        func offset(_ cursorCol: Int) -> Double {
            FitMaths.horizontalOffset(gridWidth: 4000, viewportWidth: 400, cursorCol: cursorCol, cellWidth: 8)
        }
        #expect(offset(0) == 0)
        #expect(offset(49) == 0)
        #expect(offset(50) == 51 * 8 - 400)
        #expect(offset(100) == 101 * 8 - 400)
        #expect(offset(499) == 3600)
    }

    @Test func horizontalOffsetNeverGoesOutOfRange() {
        #expect(FitMaths.horizontalOffset(gridWidth: 300, viewportWidth: 400, cursorCol: 5, cellWidth: 8) == 0)
        #expect(FitMaths.horizontalOffset(gridWidth: 4000, viewportWidth: 400, cursorCol: 700, cellWidth: 8) == 3600)
    }
}
