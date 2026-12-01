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

    @Test func verticalOffsetAnchorsTheBottomRowsAndFollowsTheCursor() {
        func offset(cursorRow: Int, current: Double) -> Double {
            FitMaths.verticalOffset(gridHeight: 3400, viewportHeight: 600, cursorRow: cursorRow, cellHeight: 17, current: current)
        }
        #expect(offset(cursorRow: 199, current: -2800) == -2800)
        #expect(offset(cursorRow: 0, current: -2800) == 0)
        // A cursor already in view leaves the offset alone.
        #expect(offset(cursorRow: 160, current: -2600) == -2600)
        // A cursor below the view moves it only as far as needed.
        #expect(offset(cursorRow: 100, current: 0) == 600 - 101 * 17)
    }

    @Test func verticalOffsetIsZeroWhenTheGridFits() {
        #expect(FitMaths.verticalOffset(gridHeight: 400, viewportHeight: 600, cursorRow: 20, cellHeight: 17, current: -50) == 0)
    }

    @Test func horizontalOffsetKeepsTheCursorColumnInView() {
        func offset(cursorCol: Int, current: Double) -> Double {
            FitMaths.horizontalOffset(gridWidth: 4000, viewportWidth: 400, cursorCol: cursorCol, cellWidth: 8, current: current)
        }
        #expect(offset(cursorCol: 10, current: 0) == 0)
        #expect(offset(cursorCol: 100, current: 0) == 101 * 8 - 400)
        #expect(offset(cursorCol: 2, current: 1000) == 16)
        #expect(offset(cursorCol: 499, current: 0) == 3600)
    }

    @Test func horizontalOffsetNeverGoesOutOfRange() {
        #expect(FitMaths.horizontalOffset(gridWidth: 300, viewportWidth: 400, cursorCol: 5, cellWidth: 8, current: 90) == 0)
        #expect(FitMaths.horizontalOffset(gridWidth: 4000, viewportWidth: 400, cursorCol: 0, cellWidth: 8, current: -50) == 0)
        #expect(FitMaths.horizontalOffset(gridWidth: 4000, viewportWidth: 400, cursorCol: 499, cellWidth: 8, current: 9999) == 3600)
    }
}
