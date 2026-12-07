import CoreGraphics
import PorttyKit
import Testing
@testable import Portty

@MainActor
@Suite("DuoPostureModelTests")
struct DuoPostureModelTests {
    private static let window = CGSize(width: 951, height: 669)

    private static func reading(
        _ regions: [DuoRegion] = [], h: DuoSizeClass = .regular, v: DuoSizeClass = .regular,
        hinge: DuoHingeStatus = .none, bars: Bool = false, window: CGSize = window
    ) -> DuoPostureModel.Reading {
        DuoPostureModel.Reading(window: window, horizontal: h, vertical: v, regions: regions, hinge: hinge,
                                verticalBars: bars)
    }

    private static let verticalFold = DuoRegion(
        kind: .division, frame: CGRect(x: 456, y: 0, width: 40, height: 669), isActive: true)

    @Test func updateStoresOnlyWhenDifferent() {
        let model = DuoPostureModel(synthetic: nil)
        model.update(Self.reading([Self.verticalFold]))
        model.update(Self.reading([Self.verticalFold]))
        #expect(model.revision == 1)
    }

    @Test func emptyThenFoldChangesOnce() {
        let model = DuoPostureModel(synthetic: nil)
        model.update(Self.reading())
        #expect(model.rootArrangement.mode == .standard)
        model.update(Self.reading([Self.verticalFold]))
        #expect(model.rootArrangement.mode == .book)
        #expect(model.revision == 2)
    }

    @Test func hingeAvailableIsSticky() {
        let model = DuoPostureModel(synthetic: nil)
        model.update(Self.reading(hinge: .partiallyOpen))
        model.update(Self.reading(hinge: .none))
        #expect(model.hingeAvailable)

        let plain = DuoPostureModel(synthetic: nil)
        let island = DuoRegion(kind: .occlusion, frame: CGRect(x: 0, y: 0, width: 402, height: 54), isActive: true)
        plain.update(Self.reading([island], hinge: .none))
        plain.update(Self.reading(hinge: .none))
        #expect(!plain.hingeAvailable)
    }

    @Test(arguments: [
        (DuoSizeClass.compact, DuoSizeClass.compact), (.compact, .regular), (.regular, .compact), (.regular, .regular),
    ])
    func noRegionsIsStandardEverywhere(h: DuoSizeClass, v: DuoSizeClass) {
        let model = DuoPostureModel(synthetic: nil)
        model.update(Self.reading(h: h, v: v))
        #expect(model.rootArrangement == DuoArrangement(mode: .standard, content: CGRect(origin: .zero, size: Self.window)))
    }

    @Test func syntheticFolds() {
        let pad = CGSize(width: 834, height: 1194)
        let horizontal = DuoPostureModel(synthetic: .horizontal)
        horizontal.update(Self.reading(window: pad))
        #expect(horizontal.reading.regions == [
            DuoRegion(kind: .division, frame: CGRect(x: 0, y: 577, width: 834, height: 40), isActive: true),
        ])
        #expect(horizontal.hingeAvailable)

        let vertical = DuoPostureModel(synthetic: .vertical)
        vertical.update(Self.reading(window: pad))
        #expect(vertical.reading.regions == [
            DuoRegion(kind: .division, frame: CGRect(x: 397, y: 0, width: 40, height: 1194), isActive: true),
        ])
        #expect(vertical.hingeAvailable)
        #expect(vertical.rootArrangement.mode == .book)

        let inactive = DuoPostureModel(synthetic: .inactive)
        inactive.update(Self.reading(window: pad))
        #expect(inactive.reading.regions == [
            DuoRegion(kind: .division, frame: CGRect(x: 397, y: 0, width: 40, height: 1194), isActive: false),
        ])
        #expect(inactive.hingeAvailable)
        #expect(inactive.rootArrangement.mode == .standard)

        // Rotation: the fold follows the window, never a constant.
        vertical.update(Self.reading(window: CGSize(width: 1194, height: 834)))
        #expect(vertical.reading.regions.map(\.frame) == [CGRect(x: 577, y: 0, width: 40, height: 834)])
    }

    @Test func arrangementLocalizes() {
        let model = DuoPostureModel(synthetic: nil)
        model.update(Self.reading([DuoRegion(
            kind: .division, frame: CGRect(x: 397, y: 0, width: 40, height: 669), isActive: true)]))
        let arrangement = model.arrangement(
            in: CGRect(x: 100, y: 0, width: 600, height: 669), laptopModeEnabled: false, surface: .terminal)
        #expect(arrangement.fold?.minX == 297)
        #expect(arrangement.mode == .book)
    }

    @Test func debugSummaryFormat() {
        let model = DuoPostureModel(synthetic: nil)
        let cameras = [
            DuoRegion(kind: .occlusion, frame: CGRect(x: 10, y: 0, width: 30, height: 30), isActive: true),
            DuoRegion(kind: .occlusion, frame: CGRect(x: 900, y: 0, width: 30, height: 30), isActive: true),
        ]
        model.update(Self.reading([Self.verticalFold] + cameras, hinge: .partiallyOpen, bars: false))
        #expect(model.debugSummary
            == "h=regular v=regular division=vertical occlusions=2 hinge=yes bars=horizontal window=951x669")
    }

    /// WR-02: the book sidebar follows the fold only to a width the split view accepts on both columns.
    @Test func bookSidebarWidthStaysUsable() {
        let width = Self.window.width
        // The real book pose: fold at 455.7, sidebar still at the Phase 4 320.
        #expect(WorkspaceRoot.bookSidebarWidth(foldMinX: 455.7, sidebarEdge: 320, windowWidth: width) == 454.7)
        // Already at the fold.
        #expect(WorkspaceRoot.bookSidebarWidth(foldMinX: 455.7, sidebarEdge: 454.7, windowWidth: width) == nil)
        // A fold at or near the leading edge, or one that leaves no detail column.
        for foldMinX: CGFloat in [-0.5, 0, 1, 200, 800, 951] {
            #expect(WorkspaceRoot.bookSidebarWidth(foldMinX: foldMinX, sidebarEdge: 320, windowWidth: width) == nil)
        }
    }

    #if DEBUG  // the test target lacks DIAGNOSTICS; the Debug app it tests has it
    /// WR-05: the probe prints a bad OS value instead of trapping on it.
    @Test func probeNumberNeverTraps() {
        #expect(probeNumber(455.7) == "456")
        #expect(probeNumber(-0.4) == "0")
        for bad: CGFloat in [.nan, .infinity, -.infinity, 1e300] {
            #expect(probeNumber(bad) == "nan")
        }
    }
    #endif
}
