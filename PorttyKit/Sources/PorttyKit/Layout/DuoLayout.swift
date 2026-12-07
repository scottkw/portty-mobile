import CoreGraphics

/// One reserved region of an iPhone Duo display, converted from the iOS 27.1 framework type by the app's adapter
/// (Portty/Workspace/DuoPostureAdapter.swift). Plain values only, so the posture logic is tested on any host.
public struct DuoRegion: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// The fold.
        case division
        /// A camera cut-out.
        case occlusion
    }

    public var kind: Kind
    /// The frame Apple returns, margins included, in the coordinate space it was read in.
    public var frame: CGRect
    /// Inactive regions still carry a non-empty frame (the margins), so callers must check this flag.
    public var isActive: Bool

    public init(kind: Kind, frame: CGRect, isActive: Bool) {
        self.kind = kind
        self.frame = frame
        self.isActive = isActive
    }
}

public enum DuoSizeClass: String, Sendable, Equatable {
    case compact, regular
}

/// The hinge state the adapter reports. `none` means no hinge was reported (no Duo, or below iOS 27.1).
public enum DuoHingeStatus: String, Sendable, Equatable {
    case none, closed, partiallyOpen, fullyOpen
}

/// What is open in the container being laid out.
public enum DuoSurface: Sendable, Equatable {
    case none, terminal, desktop
    /// Nothing open, but the detail column's centred placeholder: it takes a book page like a surface and is
    /// otherwise laid out like `none`.
    case placeholder
}

/// Everything the arrangement depends on (CONTEXT D-01). There is deliberately no field for the hinge angle, the
/// device idiom, the model identifier or the orientation: layout never reads them.
public struct DuoInput: Sendable, Equatable {
    /// The container's bounds, in the same coordinate space as `regions` (see `DuoLayout.localize`).
    public var container: CGRect
    public var horizontal: DuoSizeClass
    public var vertical: DuoSizeClass
    public var regions: [DuoRegion]
    public var laptopModeEnabled: Bool
    public var surface: DuoSurface
    public var isRightToLeft: Bool

    public init(
        container: CGRect, horizontal: DuoSizeClass, vertical: DuoSizeClass, regions: [DuoRegion],
        laptopModeEnabled: Bool, surface: DuoSurface, isRightToLeft: Bool = false
    ) {
        self.container = container
        self.horizontal = horizontal
        self.vertical = vertical
        self.regions = regions
        self.laptopModeEnabled = laptopModeEnabled
        self.surface = surface
        self.isRightToLeft = isRightToLeft
    }
}

public struct DuoArrangement: Sendable, Equatable {
    public enum Mode: String, Sendable {
        case standard, book, laptop
    }

    public var mode: Mode
    /// Where the surface (or the root content) goes.
    public var content: CGRect
    /// The active fold frame, margins included; nil when no fold spans the container.
    public var fold: CGRect?
    /// The region below the fold; laptop mode only.
    public var lower: CGRect?
    /// Active division and occlusion frames that intersect the container.
    public var keepOut: [CGRect]

    public init(mode: Mode, content: CGRect, fold: CGRect? = nil, lower: CGRect? = nil, keepOut: [CGRect] = []) {
        self.mode = mode
        self.content = content
        self.fold = fold
        self.lower = lower
        self.keepOut = keepOut
    }
}

public enum DuoFoldAxis: String, Sendable {
    /// No division reported (not a Duo, iOS 26, the outer display, or the first passes after launch).
    case none
    /// Divisions exist but none is active (flat open).
    case inactive
    /// An active division spans the container's height (book).
    case vertical
    /// An active division spans the container's width (turned partial pose, laptop).
    case horizontal
    /// An active division intersects the container without spanning it (keep-out only).
    case partial
}

/// The pure posture decision (CONTEXT D-01, D-02): size classes, container, regions, the laptop toggle and the open
/// surface in, an arrangement out.
public enum DuoLayout {
    /// Every produced rect stays at least this far from the fold (touching counts as overlapping).
    public static let foldGap: CGFloat = 1
    /// UI-SPEC U-07 (06-SPIKE-RESULTS Decision U-07 kept them).
    public static let minimumUpper: CGFloat = 120
    public static let minimumLowerTerminal: CGFloat = 120
    public static let minimumLowerDesktop: CGFloat = 188
    /// A book page narrower than this is no page: the fold is treated as absent (a stale or edge frame).
    public static let minimumPage: CGFloat = 120

    public static func foldAxis(_ input: DuoInput) -> DuoFoldAxis {
        classify(input, sane(input.regions)).axis
    }

    public static func arrangement(_ input: DuoInput) -> DuoArrangement {
        let c = input.container
        // Region frames are untrusted numbers (RESEARCH Security V5): a bad container lays out nothing.
        guard isSane(c), c.size.width > 0, c.size.height > 0 else { return DuoArrangement(mode: .standard, content: .zero) }
        let regions = sane(input.regions)
        let (axis, fold) = classify(input, regions)
        // Sorted, so the OS's array order never shows.
        let keepOut = regions
            .filter { $0.isActive && $0.frame.intersects(c) }
            .map(\.frame)
            .sorted { ($0.minY, $0.minX, $0.size.width) < ($1.minY, $1.minX, $1.size.width) }
        switch axis {
        case .vertical:
            guard let fold else { break }
            // The root keeps the system split view, which lays out the pages itself (D-06, D-10).
            guard input.surface != .none else {
                return DuoArrangement(mode: .book, content: c, fold: fold, keepOut: keepOut)
            }
            // A surface takes the larger fold-free page; a tie goes to the trailing page (D-04, D-10).
            // Regions are read with a fixed layout direction, so x always grows rightwards.
            let left = CGRect(x: c.minX, y: c.minY, width: max(0, fold.minX - foldGap - c.minX), height: c.height)
            let rightX = fold.maxX + foldGap
            let right = CGRect(x: rightX, y: c.minY, width: max(0, c.maxX - rightX), height: c.height)
            let content: CGRect
            if abs(left.width - right.width) <= 1 {
                content = input.isRightToLeft ? left : right
            } else {
                content = left.width > right.width ? left : right
            }
            // A stale frame or a fold across most of the container: never shrink the surface to nothing.
            guard content.width >= minimumPage else { break }
            return DuoArrangement(mode: .book, content: content, fold: fold, keepOut: keepOut)
        case .horizontal:
            guard let fold else { break }
            let upper = CGRect(x: c.minX, y: c.minY, width: c.width, height: max(0, fold.minY - foldGap - c.minY))
            let lowerTop = fold.maxY + foldGap
            let lower = CGRect(x: c.minX, y: lowerTop, width: c.width, height: max(0, c.maxY - lowerTop))
            guard input.surface == .terminal || input.surface == .desktop else {
                return DuoArrangement(mode: .standard, content: c, fold: fold, keepOut: keepOut)
            }
            // A stale frame at the top edge: keep the whole container rather than a surface 0 points high.
            guard upper.height >= minimumUpper else { break }
            let minimumLower = input.surface == .desktop ? minimumLowerDesktop : minimumLowerTerminal
            if input.laptopModeEnabled, input.horizontal == .regular,
               upper.height >= minimumUpper, lower.height >= minimumLower {
                return DuoArrangement(mode: .laptop, content: upper, fold: fold, lower: lower, keepOut: keepOut)
            }
            // UI-SPEC U-06 default: an open surface never straddles the fold (D-04).
            return DuoArrangement(mode: .standard, content: upper, fold: fold, keepOut: keepOut)
        case .none, .inactive, .partial:
            break
        }
        return DuoArrangement(mode: .standard, content: c, keepOut: keepOut)
    }

    /// Window-space regions into the space of a view whose window frame is `frame`.
    public static func localize(_ regions: [DuoRegion], to frame: CGRect) -> [DuoRegion] {
        regions.map { DuoRegion(kind: $0.kind, frame: $0.frame.offsetBy(dx: -frame.minX, dy: -frame.minY), isActive: $0.isActive) }
    }

    private static func isSane(_ r: CGRect) -> Bool {
        !r.isNull && r.origin.x.isFinite && r.origin.y.isFinite && r.size.width.isFinite && r.size.height.isFinite
    }

    /// Drops regions with a non-finite component or a negative size (CGRect.width would hide the sign).
    private static func sane(_ regions: [DuoRegion]) -> [DuoRegion] {
        regions.filter { isSane($0.frame) && $0.frame.size.width >= 0 && $0.frame.size.height >= 0 }
    }

    private static func classify(_ input: DuoInput, _ regions: [DuoRegion]) -> (axis: DuoFoldAxis, fold: CGRect?) {
        let c = input.container
        let divisions = regions.filter { $0.kind == .division }
        guard !divisions.isEmpty else { return (.none, nil) }
        // Inactive divisions carry a non-empty frame (the margins) but never shape the layout.
        let active = divisions.filter { $0.isActive && $0.frame.intersects(c) }.map(\.frame)
        guard !active.isEmpty else { return (.inactive, nil) }
        let wide = active.filter { $0.minX <= c.minX + foldGap && $0.maxX >= c.maxX - foldGap }
        let tall = active.filter { $0.minY <= c.minY + foldGap && $0.maxY >= c.maxY - foldGap }
        // Several spanning divisions are one fold, their union (order-independent).
        switch (wide.isEmpty, tall.isEmpty) {
        case (true, true): return (.partial, nil)
        case (false, true): return (.horizontal, union(wide))
        case (true, false): return (.vertical, union(tall))
        case (false, false):
            // Conflicting axes (never seen on a Duo): the union's longer side names the fold's axis.
            let fold = union(wide + tall)
            return (fold.width > fold.height ? .horizontal : .vertical, fold)
        }
    }

    private static func union(_ frames: [CGRect]) -> CGRect {
        frames.dropFirst().reduce(frames[0]) { $0.union($1) }
    }
}
