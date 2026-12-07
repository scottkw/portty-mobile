import PorttyKit
import SwiftUI

/// The one stable container every surface lays out in (CONTEXT D-04, D-17; RESEARCH Pattern 4): the content always
/// sits in the same view tree and only its frame follows `DuoArrangement.content`, so a pose change keeps the
/// surface's identity, connection and first responder. Never animated (UI-SPEC U-12).
struct DuoSurfaceLayout<Content: View, Lower: View>: View {
    let surface: DuoSurface
    /// nil reads the Settings toggle (plan 06-05).
    var laptopModeEnabled: Bool?
    /// Fills the whole frame, so the fold band and any free part read as the same surface (UI-SPEC U-02).
    let background: Color
    /// Where the content view goes; the arrangement's content rect unless a surface spans more (06-06's laptop desktop
    /// runs its web view across the stage, the fold band and the pad).
    let contentFrame: (DuoArrangement) -> CGRect
    @ViewBuilder let content: (DuoArrangement) -> Content
    /// Laptop mode's controls (plan 06-05). Bottom-anchored in the whole container and kept above the keyboard by the
    /// keyboard safe area, so they sit at the bottom of the lower region and ride on the keyboard when it shows, even
    /// one taller than the lower region. Present in every arrangement (empty outside laptop), so the tree never changes.
    @ViewBuilder let lower: (DuoArrangement) -> Lower

    /// Optional, so previews and hosted tests without a workspace get the standard arrangement.
    @Environment(DuoPostureModel.self) private var posture: DuoPostureModel?
    /// Hosted tests inject one on their own defaults; the app uses the shared preference.
    @Environment(LaptopModePreference.self) private var preference: LaptopModePreference?
    @Environment(\.layoutDirection) private var layoutDirection
    /// The container in window space as if no keyboard showed: the arrangement reads only this (keyboard rule 1).
    @State private var frame: CGRect = .zero
    /// The container's height above the keyboard: outside laptop mode the keyboard still shortens the content.
    @State private var visibleHeight: CGFloat = 0
    /// Which layout set the posture's surface mode, so a surface leaving never clears the one that replaced it.
    @State private var owner = UUID()

    init(
        surface: DuoSurface, laptopModeEnabled: Bool? = nil, background: Color,
        contentFrame: @escaping (DuoArrangement) -> CGRect = { $0.content },
        @ViewBuilder content: @escaping (DuoArrangement) -> Content,
        @ViewBuilder lower: @escaping (DuoArrangement) -> Lower
    ) {
        self.surface = surface
        self.laptopModeEnabled = laptopModeEnabled
        self.background = background
        self.contentFrame = contentFrame
        self.content = content
        self.lower = lower
    }

    private var arrangement: DuoArrangement {
        let rtl = layoutDirection == .rightToLeft
        let laptop = laptopModeEnabled ?? (preference ?? .shared).isEnabled
        return posture?.arrangement(in: frame, laptopModeEnabled: laptop, surface: surface, isRightToLeft: rtl)
            ?? DuoArrangement(mode: .standard, content: CGRect(origin: .zero, size: frame.size))
    }

    var body: some View {
        let arrangement = arrangement
        let placed = contentFrame(arrangement)
        // Unmeasured or the whole container: no explicit frame, so the content sizes exactly as it did before Duo.
        let whole = frame.size == .zero || placed == CGRect(origin: .zero, size: frame.size)
        // Outside laptop mode the keyboard shortens the content (a book page, the part above a fold) as it does a
        // whole-container one. Laptop content stays put above the fold and its own viewport handles the keyboard.
        let rect = arrangement.mode == .laptop || visibleHeight <= 0 ? placed
            : CGRect(x: placed.minX, y: placed.minY, width: placed.width,
                     height: max(0, min(placed.maxY, visibleHeight) - placed.minY))
        // Padding, not offset, so safe areas, hit testing and accessibility frames follow the content. The rect's x
        // grows rightwards, so in right-to-left the leading inset is measured from the right edge.
        let leadingInset = layoutDirection == .rightToLeft ? frame.width - rect.maxX : rect.minX
        ZStack(alignment: .topLeading) {
            background.ignoresSafeArea()
            content(arrangement)
                .frame(width: whole ? nil : rect.width, height: whole ? nil : rect.height)
                .padding(.leading, whole ? 0 : leadingInset)
                .padding(.top, whole ? 0 : rect.minY)
                // Zero minimums: the container takes its proposed size, never the content's. Sized by the content, a
                // narrowing container (book sidebar 320 -> 454.7 pt) kept the old width and measured it back (L10).
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                // Laptop: the terminal stays put above the fold and its own viewport handles the keyboard. Elsewhere
                // the keyboard shortens the content as before. A dynamic edge set keeps one modifier, so one identity.
                .ignoresSafeArea(.keyboard, edges: arrangement.mode == .laptop ? .all : [])
            lower(arrangement)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        // Measured without the keyboard, so showing or hiding it never changes the arrangement (keyboard rule 1). The
        // reader sits inside ignoresSafeArea: after it, a reader gets the unexpanded, keyboard-shortened frame, and on
        // the Duo's laptop pose (keyboard top at the fold) that frame loses the fold and leaves laptop mode.
        .background {
            Color.clear
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
                .ignoresSafeArea(.keyboard)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
        .onChange(of: arrangement.mode, initial: true) { old, mode in
            posture?.setSurfaceMode(mode, owner: owner)
            // UI-SPEC U-13: one layout-changed notification per arrangement change.
            if old != mode { AccessibilityNotification.LayoutChanged().post() }
        }
        .onDisappear { posture?.clearSurfaceMode(owner: owner) }
    }
}

extension DuoSurfaceLayout where Lower == EmptyView {
    init(
        surface: DuoSurface, laptopModeEnabled: Bool? = nil, background: Color,
        contentFrame: @escaping (DuoArrangement) -> CGRect = { $0.content },
        @ViewBuilder content: @escaping (DuoArrangement) -> Content
    ) {
        self.init(
            surface: surface, laptopModeEnabled: laptopModeEnabled, background: background, contentFrame: contentFrame,
            content: content
        ) { _ in
            EmptyView()
        }
    }
}
