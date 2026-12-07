import SwiftUI
import PorttyKit

// The only product file that names iPhone Duo APIs (CONTEXT D-02, D-05; DIAGNOSTICS' DuoProbeView is the one other).
// Every use sits behind iOS 27.1 availability. Below that, every reader reports no regions, no hinge and horizontal
// bars, so the app builds at deployment target 26.0 and runs on iOS 26. The hinge angle is never read (D-03).

@MainActor
enum DuoRegionReading {
    /// Fold and camera regions in the proxy's coordinate space, inactive ones included. Framework region types never
    /// leave this file. Regions are empty for the first layout passes after launch: never cache this result.
    static func read(_ proxy: GeometryProxy) -> [DuoRegion] {
        guard #available(iOS 27.1, *) else { return [] }
        return regions(proxy, .division, as: .division) + regions(proxy, .occlusion, as: .occlusion)
    }

    @available(iOS 27.1, *)
    private static func regions(_ proxy: GeometryProxy, _ kind: ReservedRegion.Kind, as duoKind: DuoRegion.Kind)
        -> [DuoRegion]
    {
        proxy.reservedRegions(kind: kind, options: .includeInactive, layoutDirectionBehavior: .fixed)
            .map { DuoRegion(kind: duoKind, frame: $0.frame, isActive: $0.isActive) }
    }
}

/// Reports the hinge status: the initial state, then every update. Status only, never the angle (D-03).
/// On a device with no hinge neither onHingeChange nor UIHingeInteraction ever calls back (spike S12, iPhone 17 on
/// iOS 27.2), so `.none` is reported on appear unless a hinge callback came first. On the Duo onHingeChange delivers
/// the initial state on its own (spike S2).
struct DuoHingeObserver: ViewModifier {
    let onChange: (DuoHingeStatus) -> Void
    @State private var heard = false

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content
                .onAppear { if !heard { onChange(.none) } }
                .onHingeChange { _, new in
                    heard = true
                    onChange(Self.status(new.hinge))
                }
        } else {
            content.onAppear { onChange(.none) }
        }
    }

    @available(iOS 27.1, *)
    private static func status(_ hinge: DeviceHinge?) -> DuoHingeStatus {
        switch hinge?.status {
        case .closed?: .closed
        case .partiallyOpen?: .partiallyOpen
        case .fullyOpen?: .fullyOpen
        default: .none
        }
    }
}

/// Reports whether the system draws toolbars vertically here (outer display, inner landscape). False below iOS 27.1.
struct DuoBarEdgeReader: View {
    let onChange: (Bool) -> Void

    var body: some View {
        if #available(iOS 27.1, *) {
            BarEdge(onChange: onChange)
        } else {
            Color.clear.onAppear { onChange(false) }
        }
    }
}

@available(iOS 27.1, *)
private struct BarEdge: View {
    @Environment(\.toolbarVerticalEdge) private var edge
    let onChange: (Bool) -> Void

    var body: some View {
        Color.clear.onChange(of: edge != nil, initial: true) { _, vertical in onChange(vertical) }
    }
}

/// The window's one posture reader (RESEARCH Pattern 2). Put it in a full-window background that ignores the safe
/// area, so its space is the window's and occlusions in the insets are seen. It pushes a reading into the model from
/// onChange, never during body evaluation; the model stores only readings that differ.
struct DuoPostureReader: View {
    let model: DuoPostureModel
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.verticalSizeClass) private var vertical
    @State private var hinge = DuoHingeStatus.none
    /// Bumped by every hinge callback: Open and Book have the same window size, so the size alone would not re-read
    /// the regions when the fold becomes active.
    @State private var hingeTick = 0
    @State private var verticalBars = false

    var body: some View {
        // Read here, so a change re-evaluates this body and with it the reader below.
        let status = hinge, bars = verticalBars
        let _ = hingeTick
        let h: DuoSizeClass = horizontal == .regular ? .regular : .compact
        let v: DuoSizeClass = vertical == .regular ? .regular : .compact
        GeometryReader { proxy in
            let reading = DuoPostureModel.Reading(
                window: proxy.size, horizontal: h, vertical: v, regions: DuoRegionReading.read(proxy), hinge: status,
                verticalBars: bars)
            Color.clear.onChange(of: reading, initial: true) { _, new in model.update(new) }
        }
        .modifier(DuoHingeObserver { status in
            hinge = status
            hingeTick &+= 1
        })
        .background(DuoBarEdgeReader { verticalBars = $0 })
    }
}
