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

    @Test func activeVerticalWithNoSurfaceIsBookOverTheWholeContainer() {
        let input = Self.input([DuoRegion(kind: .division, frame: Self.verticalFold, isActive: true)], laptop: true)
        #expect(DuoLayout.foldAxis(input) == .vertical)
        #expect(DuoLayout.arrangement(input) == DuoArrangement(
            mode: .book, content: Self.box, fold: Self.verticalFold, keepOut: [Self.verticalFold]))
    }

    /// A detail column cut by the fold near its leading edge: the surface goes to the larger, trailing part.
    @Test(arguments: [DuoSurface.terminal, .desktop])
    func bookSurfaceTakesTheLargerPart(surface: DuoSurface) {
        let fold = CGRect(x: 60, y: -50, width: 40, height: 700)
        let input = Self.input([DuoRegion(kind: .division, frame: fold, isActive: true)], surface: surface)
        let arrangement = DuoLayout.arrangement(input)
        #expect(arrangement.mode == .book)
        #expect(arrangement.content == CGRect(x: 101, y: 0, width: 799, height: 600))
        #expect(arrangement.content.minX > fold.maxX)
        // A fold near the trailing edge gives the leading part.
        let late = CGRect(x: 800, y: 0, width: 40, height: 600)
        let other = DuoLayout.arrangement(Self.input([DuoRegion(kind: .division, frame: late, isActive: true)],
                                                     surface: surface))
        #expect(other.content == CGRect(x: 0, y: 0, width: 799, height: 600))
        #expect(other.content.maxX < late.minX)
    }

    /// The placeholder takes the trailing page in book and the whole container with a horizontal fold.
    @Test func placeholderTakesABookPageOnly() {
        let book = DuoLayout.arrangement(Self.input([Self.division(Self.verticalFold)], surface: .placeholder))
        #expect(book.content == CGRect(x: 471, y: 0, width: 429, height: 600))
        let flat = DuoLayout.arrangement(Self.input([Self.division(Self.horizontalFold)], laptop: true,
                                                    surface: .placeholder))
        #expect(flat.mode == .standard)
        #expect(flat.content == Self.box)
    }

    /// A centred fold: the right part, or the left part in right-to-left.
    @Test(arguments: [false, true])
    func bookTieGoesToTheTrailingPage(rtl: Bool) {
        var input = Self.input([DuoRegion(kind: .division, frame: Self.verticalFold, isActive: true)], surface: .terminal)
        input.isRightToLeft = rtl
        let content = DuoLayout.arrangement(input).content
        #expect(content == (rtl ? CGRect(x: 0, y: 0, width: 429, height: 600) : CGRect(x: 471, y: 0, width: 429, height: 600)))
        #expect(rtl ? content.maxX < Self.verticalFold.minX : content.minX > Self.verticalFold.maxX)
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

    // MARK: Hardening (plan 06-03 Task 2)

    private static func division(_ frame: CGRect, active: Bool = true) -> DuoRegion {
        DuoRegion(kind: .division, frame: frame, isActive: active)
    }

    private static func occlusion(_ frame: CGRect, active: Bool = true) -> DuoRegion {
        DuoRegion(kind: .occlusion, frame: frame, isActive: active)
    }

    @Test(arguments: [
        CGRect(x: CGFloat.nan, y: 0, width: 40, height: 600),
        CGRect(x: 430, y: 0, width: CGFloat.infinity, height: 600),
        CGRect(x: 430, y: 0, width: 40, height: -CGFloat.infinity),
        CGRect(origin: CGPoint(x: 430, y: 0), size: CGSize(width: -40, height: 600)),
        CGRect(origin: CGPoint(x: 0, y: 280), size: CGSize(width: 900, height: -40)),
    ])
    func malformedDropped(frame: CGRect) {
        for region in [Self.division(frame), Self.occlusion(frame)] {
            let input = Self.input([region], laptop: true, surface: .terminal)
            #expect(DuoLayout.arrangement(input) == DuoArrangement(mode: .standard, content: Self.box))
        }
    }

    @Test(arguments: [
        CGRect(x: CGFloat.nan, y: 0, width: 900, height: 600), CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 600),
        CGRect(x: 0, y: 0, width: 0, height: 600), CGRect(x: 0, y: 0, width: 900, height: 0), CGRect.null,
    ])
    func malformedContainerIsDegenerateStandard(container: CGRect) {
        let input = DuoInput(container: container, horizontal: .regular, vertical: .regular,
                             regions: [Self.division(Self.verticalFold)], laptopModeEnabled: true, surface: .terminal)
        #expect(DuoLayout.arrangement(input) == DuoArrangement(mode: .standard, content: .zero))
    }

    @Test func outsideIgnored() {
        for frame in [CGRect(x: 1000, y: 0, width: 40, height: 600), CGRect(x: 0, y: -100, width: 900, height: 40)] {
            let arrangement = DuoLayout.arrangement(Self.input([Self.division(frame)], surface: .terminal))
            #expect(arrangement == DuoArrangement(mode: .standard, content: Self.box))
        }
    }

    /// Touching counts as an intrusion: every rect keeps a strict gap, also where a container edge meets a fold edge.
    @Test(arguments: [DuoSurface.terminal, .desktop])
    func touchingEdgeIsIntrusion(surface: DuoSurface) {
        let horizontal = DuoLayout.arrangement(Self.input([Self.division(Self.horizontalFold)], laptop: true,
                                                          surface: surface))
        #expect(horizontal.content.maxY < Self.horizontalFold.minY)
        #expect(horizontal.lower!.minY > Self.horizontalFold.maxY)
        // The fold's bottom edge is the container's bottom edge.
        let bottom = CGRect(x: 0, y: 560, width: 900, height: 40)
        let low = DuoLayout.arrangement(Self.input([Self.division(bottom)], laptop: true, surface: surface))
        #expect(low.mode == .standard)
        #expect(low.content.maxY < bottom.minY)
        // Book: the fold's leading edge is the container's leading edge.
        let edge = CGRect(x: 0, y: 0, width: 40, height: 600)
        let book = DuoLayout.arrangement(Self.input([Self.division(edge)], surface: surface))
        #expect(book.mode == .book)
        #expect(book.content.minX > edge.maxX)
        let centred = DuoLayout.arrangement(Self.input([Self.division(Self.verticalFold)], surface: surface))
        #expect(centred.content.minX > Self.verticalFold.maxX)
    }

    /// WR-01: a fold that would leave the surface (almost) nothing is treated as no fold, never a 0-point surface.
    @Test(arguments: [DuoSurface.terminal, .desktop, .placeholder])
    func edgeFoldNeverLeavesAnEmptySurface(surface: DuoSurface) {
        let top = CGRect(x: 0, y: 0, width: 900, height: 40)
        // Spans the height and leaves pages of 0 and 49 points.
        let wideBook = CGRect(x: 0, y: 0, width: 850, height: 600)
        for (fold, laptop) in [(top, false), (top, true), (wideBook, false)] {
            let arrangement = DuoLayout.arrangement(Self.input([Self.division(fold)], laptop: laptop, surface: surface))
            #expect(arrangement.mode == .standard)
            #expect(arrangement.content == Self.box)
        }
    }

    @Test(arguments: [DuoSurface.none, .terminal, .desktop])
    func shuffledSameArrangement(surface: DuoSurface) {
        let regions = [
            Self.division(Self.horizontalFold),
            Self.occlusion(CGRect(x: 800, y: 0, width: 40, height: 40)),
            Self.occlusion(CGRect(x: 20, y: 0, width: 30, height: 30)),
        ]
        let orders = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]
        let results = orders.map { order in
            DuoLayout.arrangement(Self.input(order.map { regions[$0] }, laptop: true, surface: surface))
        }
        #expect(Set(results.map { "\($0)" }).count == 1)
        let keepOut = results[0].keepOut
        #expect(keepOut == keepOut.sorted { ($0.minY, $0.minX, $0.width) < ($1.minY, $1.minX, $1.width) })
        #expect(keepOut.first == CGRect(x: 20, y: 0, width: 30, height: 30))
    }

    @Test func twoDivisionsUseUnion() {
        let a = CGRect(x: 0, y: 280, width: 900, height: 20)
        let b = CGRect(x: 0, y: 300, width: 900, height: 20)
        let input = Self.input([Self.division(b), Self.division(a)], laptop: true, surface: .terminal)
        let arrangement = DuoLayout.arrangement(input)
        #expect(arrangement.fold == a.union(b))
        #expect(arrangement.content.maxY < a.minY)
        #expect(arrangement.lower!.minY > b.maxY)
        // Vertical halves of a book fold.
        let left = CGRect(x: 430, y: 0, width: 20, height: 600), right = CGRect(x: 450, y: 0, width: 20, height: 600)
        #expect(DuoLayout.arrangement(Self.input([Self.division(right), Self.division(left)])).fold == Self.verticalFold)
    }

    @Test func conflictingSpanningAxesUseTheUnionsLongerSide() {
        // Both span: the union is 900 x 600, wider than tall, so the fold is horizontal.
        let input = Self.input([Self.division(Self.verticalFold), Self.division(Self.horizontalFold)])
        #expect(DuoLayout.foldAxis(input) == .horizontal)
    }

    /// A Split View half beside the fold: the division crosses the container without spanning it.
    @Test func partialIsKeepOutOnly() {
        let half = CGRect(x: 0, y: 0, width: 600, height: 600)
        let input = DuoInput(container: half, horizontal: .regular, vertical: .regular,
                             regions: [Self.division(CGRect(x: 580, y: 0, width: 40, height: 300))],
                             laptopModeEnabled: true, surface: .terminal)
        #expect(DuoLayout.arrangement(input).mode == .standard)
        #expect(DuoLayout.arrangement(input).keepOut == [CGRect(x: 580, y: 0, width: 40, height: 300)])
    }

    @Test func compactNeverLaptop() {
        let arrangement = DuoLayout.arrangement(Self.input([Self.division(Self.horizontalFold)], h: .compact,
                                                           laptop: true, surface: .terminal))
        #expect(arrangement.mode == .standard)
        #expect(arrangement.content.maxY < Self.horizontalFold.minY)
        #expect(arrangement.lower == nil)
    }

    @Test func minimumsPerSurface() {
        // 150 points below the fold: laptop for a terminal, standard for a desktop.
        let lower150 = CGRect(x: 0, y: 409, width: 900, height: 40)
        #expect(DuoLayout.arrangement(Self.input([Self.division(lower150)], laptop: true, surface: .terminal)).mode == .laptop)
        #expect(DuoLayout.arrangement(Self.input([Self.division(lower150)], laptop: true, surface: .desktop)).mode == .standard)
        // 100 points above: standard for both.
        let upper100 = CGRect(x: 0, y: 101, width: 900, height: 40)
        for surface in [DuoSurface.terminal, .desktop] {
            #expect(DuoLayout.arrangement(Self.input([Self.division(upper100)], laptop: true, surface: surface)).mode == .standard)
        }
        // Exactly at the minimums counts as meeting them: 120 above, 120 below (terminal) and 188 below (desktop).
        let exactTerminal = CGRect(x: 0, y: 121, width: 900, height: 600 - 121 - 121)
        #expect(DuoLayout.arrangement(Self.input([Self.division(exactTerminal)], laptop: true, surface: .terminal)).mode == .laptop)
        let exactDesktop = CGRect(x: 0, y: 121, width: 900, height: 600 - 121 - 189)
        #expect(DuoLayout.arrangement(Self.input([Self.division(exactDesktop)], laptop: true, surface: .desktop)).mode == .laptop)
    }

    @Test func idempotent() {
        let on = Self.input([Self.division(Self.horizontalFold)], laptop: true, surface: .terminal)
        var off = on
        off.laptopModeEnabled = false
        let first = DuoLayout.arrangement(on)
        #expect(DuoLayout.arrangement(on) == first)
        #expect(DuoLayout.arrangement(off).mode == .standard)
        #expect(DuoLayout.arrangement(on) == first)
        #expect(first.mode == .laptop)
    }

    @Test func occlusionKeepOut() {
        let active = CGRect(x: 800, y: 0, width: 40, height: 40), inactive = CGRect(x: 10, y: 0, width: 40, height: 40)
        let regions = [Self.occlusion(active), Self.occlusion(inactive, active: false)]
        let plain = DuoLayout.arrangement(Self.input(regions, surface: .terminal))
        #expect(plain == DuoArrangement(mode: .standard, content: Self.box, keepOut: [active]))
        // Occlusions never change the mode.
        let book = DuoLayout.arrangement(Self.input(regions + [Self.division(Self.verticalFold)], surface: .terminal))
        #expect(book.mode == .book)
        #expect(book.keepOut == [Self.verticalFold, active])  // sorted by minY, then minX
    }

    /// Decision D-03 dropped the hinge gate: there is no hinge input, the active division alone decides.
    @Test func activeDivisionAloneDecides() {
        #expect(DuoLayout.arrangement(Self.input([Self.division(Self.verticalFold)], surface: .terminal)).mode == .book)
        #expect(DuoLayout.arrangement(Self.input([Self.division(Self.verticalFold, active: false)], surface: .terminal)).mode == .standard)
    }

    // MARK: DUO-04 half-width Split View on the Duo (plan 06-04)
    // synthetic: emulates iPhone Split View on the Duo inner display. Test vectors from the research geometry table:
    // a fixed 50/50 split of the 951 x 669 inner display, side by side in landscape and stacked in portrait, with a
    // 1-point divider; the fold is a 40-point band across the window's middle. Never real Split View.

    private static let landscape = CGRect(x: 0, y: 0, width: 951, height: 669)
    private static let portrait = CGRect(x: 0, y: 0, width: 669, height: 951)
    private static let landscapeFold = CGRect(x: 455.5, y: 0, width: 40, height: 669)
    private static let portraitFold = CGRect(x: 0, y: 455.5, width: 669, height: 40)

    /// The arrangement inside one half, as the posture model computes it: the half's own bounds and localized regions.
    private static func half(
        _ frame: CGRect, _ regions: [DuoRegion], laptop: Bool = false, surface: DuoSurface
    ) -> DuoArrangement {
        DuoLayout.arrangement(DuoInput(
            container: CGRect(origin: .zero, size: frame.size), horizontal: .compact, vertical: .regular,
            regions: DuoLayout.localize(regions, to: frame), laptopModeEnabled: laptop, surface: surface))
    }

    /// synthetic: emulates iPhone Split View on the Duo inner display. Flat open (inactive fold): every half is the
    /// standard compact arrangement over its whole bounds with nothing kept out.
    @Test(arguments: [
        (CGRect(x: 0, y: 0, width: 475, height: 669), landscapeFold),
        (CGRect(x: 476, y: 0, width: 475, height: 669), landscapeFold),
        (CGRect(x: 0, y: 0, width: 669, height: 475), portraitFold),
        (CGRect(x: 0, y: 476, width: 669, height: 475), portraitFold),
    ])
    func duo04_splitHalfFlatIsCompactStandard(half frame: CGRect, fold: CGRect) {
        for surface in [DuoSurface.none, .terminal] {
            let arrangement = Self.half(frame, [Self.division(fold, active: false)], laptop: true, surface: surface)
            #expect(arrangement.mode == .standard)
            #expect(arrangement.content == CGRect(origin: .zero, size: frame.size))
            #expect(arrangement.keepOut.isEmpty)
            #expect(arrangement.fold == nil)
        }
    }

    /// synthetic: emulates iPhone Split View on the Duo inner display. The trailing side-by-side half beside an active
    /// fold: the fold is kept out, a terminal keeps a strict gap from it, and nothing is laptop.
    @Test func duo04_splitHalfBesideActiveFoldKeepsOut() {
        let frame = CGRect(x: 476, y: 0, width: 475, height: 669)
        let local = Self.landscapeFold.offsetBy(dx: -frame.minX, dy: 0)
        let terminal = Self.half(frame, [Self.division(Self.landscapeFold)], laptop: true, surface: .terminal)
        #expect(terminal.keepOut == [local])
        #expect(terminal.content.minX > local.maxX)
        #expect(terminal.content.maxX <= frame.width)
        #expect(terminal.mode != .laptop)
        let none = Self.half(frame, [Self.division(Self.landscapeFold)], laptop: true, surface: .none)
        #expect(none.content == CGRect(origin: .zero, size: frame.size))
        #expect(none.mode != .laptop)
    }

    /// synthetic: emulates iPhone Split View on the Duo inner display. The top stacked half with an active horizontal
    /// fold across its width and the toggle on is never laptop (compact width); the terminal ends above the fold.
    @Test func duo04_splitHalfNeverLaptop() {
        let frame = CGRect(x: 0, y: 0, width: 669, height: 475)
        let arrangement = Self.half(frame, [Self.division(Self.portraitFold)], laptop: true, surface: .terminal)
        #expect(arrangement.mode != .laptop)
        #expect(arrangement.lower == nil)
        #expect(arrangement.content.maxY < Self.portraitFold.minY)
        #expect(arrangement.content.minY == 0)
    }
}
