import PorttyKit
import SwiftUI

/// The one stable container every surface lays out in (CONTEXT D-04, D-17; RESEARCH Pattern 4): the content always
/// sits in the same view tree and only its frame follows `DuoArrangement.content`, so a pose change keeps the
/// surface's identity, connection and first responder. Never animated (UI-SPEC U-12).
struct DuoSurfaceLayout<Content: View>: View {
    let surface: DuoSurface
    /// Plan 06-05 passes the Settings toggle.
    var laptopModeEnabled = false
    /// Fills the whole frame, so the fold band and any free part read as the same surface (UI-SPEC U-02).
    let background: Color
    @ViewBuilder let content: (DuoArrangement) -> Content

    /// Optional, so previews and hosted tests without a workspace get the standard arrangement.
    @Environment(DuoPostureModel.self) private var posture: DuoPostureModel?
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var frame: CGRect = .zero

    private var arrangement: DuoArrangement {
        let rtl = layoutDirection == .rightToLeft
        return posture?.arrangement(in: frame, laptopModeEnabled: laptopModeEnabled, surface: surface,
                                    isRightToLeft: rtl)
            ?? DuoArrangement(mode: .standard, content: CGRect(origin: .zero, size: frame.size))
    }

    var body: some View {
        let arrangement = arrangement
        let rect = arrangement.content
        // Unmeasured or the whole container: no explicit frame, so the content sizes exactly as it did before Duo.
        let whole = frame.size == .zero || rect == CGRect(origin: .zero, size: frame.size)
        // Padding, not offset, so safe areas, hit testing and accessibility frames follow the content. The rect's x
        // grows rightwards, so in right-to-left the leading inset is measured from the right edge.
        let leadingInset = layoutDirection == .rightToLeft ? frame.width - rect.maxX : rect.minX
        ZStack(alignment: .topLeading) {
            background.ignoresSafeArea()
            content(arrangement)
                .frame(width: whole ? nil : rect.width, height: whole ? nil : rect.height)
                .padding(.leading, whole ? 0 : leadingInset)
                .padding(.top, whole ? 0 : rect.minY)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        .onChange(of: arrangement.mode, initial: true) { _, mode in posture?.surfaceMode = mode }
        .onDisappear { posture?.surfaceMode = nil }
    }
}
