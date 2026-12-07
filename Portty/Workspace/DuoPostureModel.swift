import PorttyKit
import SwiftUI

/// One window's posture (CONTEXT D-01, D-02): the last reading from `DuoPostureReader`, and the arrangement
/// `DuoLayout` computes from it. Never the hinge angle, idiom or orientation.
@MainActor
@Observable
final class DuoPostureModel {
    struct Reading: Sendable, Equatable {
        var window: CGSize
        var horizontal: DuoSizeClass
        var vertical: DuoSizeClass
        var regions: [DuoRegion]
        var hinge: DuoHingeStatus
        var verticalBars: Bool

        static let empty = Reading(
            window: .zero, horizontal: .compact, vertical: .regular, regions: [], hinge: .none, verticalBars: false)
    }

    private(set) var reading = Reading.empty
    /// Counts stored changes (a repeated reading stores nothing, so it updates no view).
    private(set) var revision = 0
    /// Sticky for the scene (06-SPIKE-RESULTS Decision D-16): a hinge status or any division was reported once.
    /// Occlusions never count: a plain iPhone on iOS 27.x reports its Dynamic Island as one.
    private(set) var hingeAvailable = false
    /// Set by an open surface (plan 06-03 on); the DEBUG readout prefers it to the root arrangement, and laptop mode
    /// collapses the sidebar and moves the terminal controls on it (plan 06-05).
    private(set) var surfaceMode: DuoArrangement.Mode?
    @ObservationIgnored private var surfaceOwner: UUID?

    func setSurfaceMode(_ mode: DuoArrangement.Mode, owner: UUID) {
        surfaceOwner = owner
        if surfaceMode != mode { surfaceMode = mode }
    }

    /// Only the surface that set the mode clears it: when surfaces swap, the new one may appear before the old one goes.
    func clearSurfaceMode(owner: UUID) {
        guard surfaceOwner == owner else { return }
        surfaceOwner = nil
        surfaceMode = nil
    }

    #if DEBUG
    /// `-uitest-fold horizontal|vertical|inactive` (D-18): a synthetic fold across the middle of the window, so the
    /// iPhone and iPad Simulators run the Duo arrangements through the real app. Proves nothing about a real Duo.
    enum SyntheticFold: String {
        case horizontal, vertical, inactive

        static func fromLaunchArguments() -> SyntheticFold? {
            let arguments = UITestArguments.current()
            guard let index = arguments.firstIndex(of: "-uitest-fold"), index + 1 < arguments.count else { return nil }
            return SyntheticFold(rawValue: arguments[index + 1])
        }

        /// One 40-point division (margins included) centred in the reading's window, so rotation moves it.
        func apply(to reading: Reading) -> Reading {
            let size = reading.window
            let thickness: CGFloat = 40
            let frame = self == .horizontal
                ? CGRect(x: 0, y: (size.height - thickness) / 2, width: size.width, height: thickness)
                : CGRect(x: (size.width - thickness) / 2, y: 0, width: thickness, height: size.height)
            var result = reading
            result.regions = [DuoRegion(kind: .division, frame: frame, isActive: self != .inactive)]
            result.hinge = self == .inactive ? .fullyOpen : .partiallyOpen
            return result
        }
    }

    @ObservationIgnored private let synthetic: SyntheticFold?

    init(synthetic: SyntheticFold? = SyntheticFold.fromLaunchArguments()) {
        self.synthetic = synthetic
    }
    #else
    init() {}
    #endif

    func update(_ incoming: Reading) {
        #if DEBUG
        let new = synthetic?.apply(to: incoming) ?? incoming
        #else
        let new = incoming
        #endif
        if !hingeAvailable, new.hinge != .none || new.regions.contains(where: { $0.kind == .division }) {
            hingeAvailable = true
        }
        guard new != reading else { return }
        reading = new
        revision += 1
    }

    var rootArrangement: DuoArrangement {
        DuoLayout.arrangement(input(container: windowRect, regions: usableRegions, laptop: false, surface: .none))
    }

    /// The arrangement for a view whose frame in window (global) coordinates is `globalFrame`.
    func arrangement(
        in globalFrame: CGRect, laptopModeEnabled: Bool, surface: DuoSurface, isRightToLeft: Bool = false
    ) -> DuoArrangement {
        DuoLayout.arrangement(input(
            container: CGRect(origin: .zero, size: globalFrame.size),
            regions: DuoLayout.localize(usableRegions, to: globalFrame),
            laptop: laptopModeEnabled, surface: surface, isRightToLeft: isRightToLeft))
    }

    #if DEBUG
    /// `h=… v=… division=… occlusions=… hinge=… bars=… window=WxH`, read by DuoUITestCase.
    var debugSummary: String {
        let root = input(container: windowRect, regions: usableRegions, laptop: false, surface: .none)
        let occlusions = reading.regions.filter { $0.kind == .occlusion && $0.isActive }.count
        return "h=\(reading.horizontal.rawValue) v=\(reading.vertical.rawValue) division=\(DuoLayout.foldAxis(root).rawValue) "
            + "occlusions=\(occlusions) hinge=\(hingeAvailable ? "yes" : "no") "
            + "bars=\(reading.verticalBars ? "vertical" : "horizontal") "
            + "window=\(Int(reading.window.width.rounded()))x\(Int(reading.window.height.rounded()))"
    }
    #endif

    private var windowRect: CGRect { CGRect(origin: .zero, size: reading.window) }

    /// After a posture change the Duo reports 1-2 passes of stale active division frames that reach outside the
    /// window (spike: a division starting 203 points above the closed outer display). Such a frame is not a fold yet.
    private var usableRegions: [DuoRegion] {
        let bounds = windowRect.insetBy(dx: -DuoLayout.foldGap, dy: -DuoLayout.foldGap)
        return reading.regions.filter { $0.kind != .division || !$0.isActive || bounds.contains($0.frame) }
    }

    private func input(
        container: CGRect, regions: [DuoRegion], laptop: Bool, surface: DuoSurface, isRightToLeft: Bool = false
    ) -> DuoInput {
        DuoInput(container: container, horizontal: reading.horizontal, vertical: reading.vertical, regions: regions,
                 laptopModeEnabled: laptop, surface: surface, isRightToLeft: isRightToLeft)
    }
}

#if DEBUG
/// Invisible, non-hit-testable accessibility elements in window coordinates for XCUITest (UI-SPEC identifier table).
struct DuoDebugMarkers: View {
    let model: DuoPostureModel

    var body: some View {
        let root = model.rootArrangement
        let occlusions = model.reading.regions.filter { $0.kind == .occlusion && $0.isActive }.map(\.frame)
        ZStack(alignment: .topLeading) {
            marker("duo.arrangement", (model.surfaceMode ?? root.mode).rawValue, CGRect(x: 0, y: 0, width: 1, height: 1))
            marker("duo.inputs", model.debugSummary, CGRect(x: 1, y: 0, width: 1, height: 1))
            if let fold = root.fold { marker("duo.fold", "", fold) }
            ForEach(occlusions.indices, id: \.self) { marker("duo.occlusion", "", occlusions[$0]) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private func marker(_ id: String, _ value: String, _ frame: CGRect) -> some View {
        Color.clear
            .frame(width: frame.width, height: frame.height)
            .accessibilityElement()
            .accessibilityLabel(id)
            .accessibilityValue(value)
            .accessibilityIdentifier(id)
            .position(x: frame.midX, y: frame.midY)
    }
}
#endif
