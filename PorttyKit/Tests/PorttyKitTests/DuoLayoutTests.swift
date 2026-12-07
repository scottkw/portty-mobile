import CoreGraphics
import Testing
@testable import PorttyKit

@Suite("DuoLayoutTests")
struct DuoLayoutTests {
    @Test func regionKeepsItsFieldsAndActiveFlagMatters() {
        let frame = CGRect(x: 0, y: 321, width: 669, height: 40)
        let active = DuoRegion(kind: .division, frame: frame, isActive: true)
        #expect(active.kind == .division)
        #expect(active.frame == frame)
        #expect(active.isActive)
        #expect(active != DuoRegion(kind: .division, frame: frame, isActive: false))
    }

    // Synthetic frames only: a 900 x 600 container with a 40-point fold band across its middle.
    private static let box = CGRect(x: 0, y: 0, width: 900, height: 600)
    private static let verticalFold = CGRect(x: 430, y: 0, width: 40, height: 600)
    private static let horizontalFold = CGRect(x: 0, y: 280, width: 900, height: 40)

    private static func input(
        _ regions: [DuoRegion], h: DuoSizeClass = .regular, v: DuoSizeClass = .regular, laptop: Bool = false,
        surface: DuoSurface = .none
    ) -> DuoInput {
        DuoInput(container: box, horizontal: h, vertical: v, regions: regions, laptopModeEnabled: laptop,
                 surface: surface)
    }

    @Test(arguments: [
        (DuoSizeClass.compact, DuoSizeClass.compact), (.compact, .regular), (.regular, .compact), (.regular, .regular),
    ])
    func noRegionsIsStandard(h: DuoSizeClass, v: DuoSizeClass) {
        let input = Self.input([], h: h, v: v, laptop: true, surface: .terminal)
        #expect(DuoLayout.foldAxis(input) == .none)
        #expect(DuoLayout.arrangement(input) == DuoArrangement(mode: .standard, content: Self.box))
    }

    @Test func inactiveDivisionIsStandardWithNoKeepOut() {
        let input = Self.input([DuoRegion(kind: .division, frame: Self.verticalFold, isActive: false)], surface: .terminal)
        #expect(DuoLayout.foldAxis(input) == .inactive)
        let arrangement = DuoLayout.arrangement(input)
        #expect(arrangement.mode == .standard)
        #expect(arrangement.content == Self.box)
        #expect(arrangement.fold == nil)
        #expect(arrangement.keepOut.isEmpty)
    }

    @Test(arguments: [DuoSurface.none, .terminal, .desktop])
    func activeVerticalIsBook(surface: DuoSurface) {
        let input = Self.input([DuoRegion(kind: .division, frame: Self.verticalFold, isActive: true)], laptop: true,
                               surface: surface)
        #expect(DuoLayout.foldAxis(input) == .vertical)
        #expect(DuoLayout.arrangement(input) == DuoArrangement(
            mode: .book, content: Self.box, fold: Self.verticalFold, keepOut: [Self.verticalFold]))
    }

    @Test(arguments: [DuoSurface.terminal, .desktop])
    func horizontalWithToggleIsLaptop(surface: DuoSurface) {
        let input = Self.input([DuoRegion(kind: .division, frame: Self.horizontalFold, isActive: true)], laptop: true,
                               surface: surface)
        #expect(DuoLayout.foldAxis(input) == .horizontal)
        let arrangement = DuoLayout.arrangement(input)
        #expect(arrangement.mode == .laptop)
        #expect(arrangement.fold == Self.horizontalFold)
        #expect(arrangement.content == CGRect(x: 0, y: 0, width: 900, height: 279))
        #expect(arrangement.lower == CGRect(x: 0, y: 321, width: 900, height: 279))
        // Strict gap on both sides.
        #expect(arrangement.content.maxY < Self.horizontalFold.minY)
        #expect(arrangement.lower!.minY > Self.horizontalFold.maxY)
    }

    @Test func horizontalWithToggleOffKeepsTheSurfaceAboveTheFold() {
        let input = Self.input([DuoRegion(kind: .division, frame: Self.horizontalFold, isActive: true)],
                               surface: .terminal)
        let arrangement = DuoLayout.arrangement(input)
        #expect(arrangement.mode == .standard)
        #expect(arrangement.content == CGRect(x: 0, y: 0, width: 900, height: 279))
        #expect(arrangement.lower == nil)
        #expect(arrangement.fold == Self.horizontalFold)
    }

    @Test func horizontalWithNoSurfaceUsesTheWholeContainer() {
        let input = Self.input([DuoRegion(kind: .division, frame: Self.horizontalFold, isActive: true)], laptop: true)
        let arrangement = DuoLayout.arrangement(input)
        #expect(arrangement.mode == .standard)
        #expect(arrangement.content == Self.box)
    }

    @Test func compactWidthOrSmallRegionIsNeverLaptop() {
        let fold = [DuoRegion(kind: .division, frame: Self.horizontalFold, isActive: true)]
        #expect(DuoLayout.arrangement(Self.input(fold, h: .compact, laptop: true, surface: .terminal)).mode == .standard)
        let low = [DuoRegion(kind: .division, frame: CGRect(x: 0, y: 420, width: 900, height: 40), isActive: true)]
        // 139 points below: enough for a terminal, not for a desktop (188).
        #expect(DuoLayout.arrangement(Self.input(low, laptop: true, surface: .terminal)).mode == .laptop)
        #expect(DuoLayout.arrangement(Self.input(low, laptop: true, surface: .desktop)).mode == .standard)
    }

    @Test func partialAndOutsideDivisions() {
        let partial = DuoRegion(kind: .division, frame: CGRect(x: 430, y: 0, width: 40, height: 300), isActive: true)
        #expect(DuoLayout.foldAxis(Self.input([partial])) == .partial)
        #expect(DuoLayout.arrangement(Self.input([partial])) == DuoArrangement(
            mode: .standard, content: Self.box, keepOut: [partial.frame]))
        let outside = DuoRegion(kind: .division, frame: CGRect(x: 1000, y: 0, width: 40, height: 600), isActive: true)
        #expect(DuoLayout.foldAxis(Self.input([outside])) == .inactive)
        #expect(DuoLayout.arrangement(Self.input([outside])).keepOut.isEmpty)
    }

    @Test func activeOcclusionIsKeepOutOnly() {
        let camera = CGRect(x: 800, y: 0, width: 40, height: 40)
        let input = Self.input([DuoRegion(kind: .occlusion, frame: camera, isActive: true)])
        #expect(DuoLayout.foldAxis(input) == .none)
        #expect(DuoLayout.arrangement(input) == DuoArrangement(mode: .standard, content: Self.box, keepOut: [camera]))
    }

    @Test func localizeSubtractsTheOrigin() {
        let regions = [DuoRegion(kind: .division, frame: CGRect(x: 397, y: 0, width: 40, height: 600), isActive: true)]
        let local = DuoLayout.localize(regions, to: CGRect(x: 100, y: 20, width: 500, height: 500))
        #expect(local == [DuoRegion(kind: .division, frame: CGRect(x: 297, y: -20, width: 40, height: 600), isActive: true)])
    }
}
