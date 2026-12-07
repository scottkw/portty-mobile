import PorttyKit
import SwiftUI

/// One window's root (CONTEXT D-01): a two-column split view at regular width, the Phase 2 stack at compact width.
/// Both read the same `WorkspaceModel`, so crossing the threshold changes only the arrangement.
struct WorkspaceRoot: View {
    @Binding var window: WindowValue
    let directory: HostDirectory
    @State private var workspace: WorkspaceModel
    /// This window's iPhone Duo posture (Phase 6), read once here for the split, the stack and every hoisted sheet.
    @State private var posture: DuoPostureModel
    /// `.all`, not `.automatic`: a bound `.automatic` hides the sidebar in iPad portrait, where the unbound Phase 4
    /// split view showed it (06-03 D01 regression).
    @State private var columns = NavigationSplitViewVisibility.all
    /// Book pose (D-10, UI-SPEC Book pose): the visibility before book, the sidebar's trailing edge in window
    /// coordinates, and the width from the fold that overrides the Phase 4 widths for this pose only.
    @State private var columnsBeforeBook: NavigationSplitViewVisibility?
    @State private var sidebarEdge: CGFloat = 0
    @State private var bookSidebarWidth: CGFloat?
    @State private var bookCheckPending = false
    /// Laptop mode (UI-SPEC U-11): the visibility before the detail column was shown alone.
    @State private var columnsBeforeLaptop: NavigationSplitViewVisibility?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(DemoMode.self) private var demoMode: DemoMode?
    #if GUEST_LINKS
    /// Optional: hosted tests build the root without the app's environment.
    @Environment(GuestLinks.self) private var guestLinks: GuestLinks?
    #endif
    private let lock = LockCoordinator.shared

    /// `posture` is a test seam (DuoContinuityTests); nil reads the window's own posture.
    init(window: Binding<WindowValue>, directory: HostDirectory, posture: DuoPostureModel? = nil) {
        _window = window
        self.directory = directory
        _posture = State(initialValue: posture ?? DuoPostureModel())
        var restored = window.wrappedValue.surface
        #if DEBUG
        // UI tests start clean; onAppear writes the nil back to the scene value.
        if ProcessInfo.processInfo.arguments.contains("-uitest-reset"),
           !WindowOpener.openedThisRun.contains(window.wrappedValue.id) { restored = nil }
        #endif
        _workspace = State(initialValue: WorkspaceModel(
            directory: directory, surface: restored, windowID: window.wrappedValue.id,
            // Demo surfaces stay out of the launch history and quick actions (Demo Mode always starts off).
            router: directory.isDemo ? nil : .shared))
    }

    var body: some View {
        // A ZStack, not a Group: a Group hands its modifiers to each child, so a size-class swap fired onDisappear
        // (closing the connection) and dropped the sheet.
        ZStack {
            if sizeClass == .regular { split } else { stack.toastOverlay(workspace.toast) }
        }
        #if DEBUG
        .overlay(alignment: .topLeading) {
            // UI tests read how many windows are connected (XCUITest has no window API, RESEARCH Q5).
            Color.clear.frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel("Windows")
                .accessibilityValue("\(SceneRegistry.shared.count)")
                .accessibilityIdentifier("workspace.windowCount")
        }
        .overlay(alignment: .topTrailing) {
            // A scripted match lifts the lock cover within 0.3 s, often between two XCUITest snapshots.
            Color.clear.frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel("Locks")
                .accessibilityValue("\(lock.lockCount)")
                .accessibilityIdentifier("lock.count")
        }
        #endif
        .background { SceneAccessor(workspace: workspace, title: workspace.windowTitle.title) }
        // The app lock's cover for this window (QUICK-03); it never gates opening a surface.
        .background { LockCoverHost(kind: lock.coverKind(phase: scenePhase)) }
        // The window's space (safe area ignored), so regions are in window coordinates and inset occlusions count.
        .background { DuoPostureReader(model: posture).ignoresSafeArea() }
        #if DEBUG
        .overlay { DuoDebugMarkers(model: posture).ignoresSafeArea() }
        #endif
        .environment(workspace)
        .environment(posture)
        .environment(workspace.store)
        // The menu commands act on the focused window only (WorkspaceCommands).
        .focusedSceneValue(workspace)
        // Above the size-class switch, so a swap keeps an open sheet.
        .sheet(item: $workspace.presentedSheet, onDismiss: {
            if workspace.settingsAfterAdd {
                workspace.settingsAfterAdd = false
                workspace.presentedSheet = .settings
            }
            if let next = workspace.afterSettings {
                workspace.afterSettings = nil
                switch next {
                case .addMacs: workspace.presentedSheet = .addMacs
                case .demo: withAnimation(.easeInOut(duration: 0.2)) { demoMode?.enter() }
                }
            }
        }) { sheet in
            sheetContent(sheet)
        }
        .onAppear {
            workspace.activate()
            if window.surface != workspace.surface { window.surface = workspace.surface }
        }
        .onDisappear { workspace.close() }
        // A row dragged out to the screen edge (CONTEXT D-04): the new window continues the activity.
        .onContinueUserActivity(WindowOpener.activityType) { workspace.open(activity: $0) }
        .onChange(of: scenePhase) { _, phase in workspace.scene(phase) }
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard phase == .active else { return }
            lock.sceneBecameActive()
            // Back from the Tailscale app or the App Store: the checklist's row 1 re-reads the interface.
            directory.refreshInterface()
            #if GUEST_LINKS
            // Back from the share sheet: shows a pending link (never opens it) and recents another window changed.
            guestLinks?.reloadPending()
            #endif
        }
        .onChange(of: posture.rootArrangement.mode == .book) { _, book in bookChanged(book) }
        .onChange(of: posture.surfaceMode == .laptop) { _, laptop in laptopChanged(laptop) }
        .onChange(of: workspace.surface) { _, surface in
            if window.surface != surface { window.surface = surface }
        }
        .onChange(of: window.surface) { _, surface in
            guard surface != workspace.surface else { return }
            if let surface { workspace.open(surface) } else { workspace.clearSurface() }
        }
    }

    private var split: some View {
        NavigationSplitView(columnVisibility: $columns) {
            HostListView(directory: directory, selection: Binding(
                get: { workspace.surface },
                // A vanished row may clear the selection; only Back to Macs clears the surface.
                set: { if let ref = $0 { workspace.open(ref) } }))
                .accessibilityIdentifier("workspace.sidebar")
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxX } action: {
                    sidebarEdge = $0
                    checkBookSidebar()
                }
                .navigationSplitViewColumnWidth(
                    min: bookSidebarWidth ?? 280, ideal: bookSidebarWidth ?? 320, max: bookSidebarWidth ?? 400)
        } detail: {
            Group {
                if let ref = workspace.surface {
                    surfaceView(ref).id(ref)
                } else {
                    noSurface
                }
            }
            .toastOverlay(workspace.toast)
        }
    }

    private var stack: some View {
        NavigationStack(path: $workspace.compactPath) {
            HostListView(directory: directory, selection: nil)
                // The system back writes an empty path, which ends a guest too (clearSurface).
                .navigationDestination(for: WorkspaceModel.CompactRoute.self) { route in
                    switch route {
                    case .surface(let ref): surfaceView(ref)
                    #if GUEST_LINKS
                    case .guest: guestScreen
                    #endif
                    }
                }
        }
    }

    /// The detail column with no own surface: a guest desktop, else the placeholder.
    @ViewBuilder
    private var noSurface: some View {
        #if GUEST_LINKS
        if workspace.guest != nil {
            guestScreen
        } else {
            placeholder
        }
        #else
        placeholder
        #endif
    }

    /// In book pose the placeholder sits on the trailing page (iOS 26 lays the detail under the sidebar).
    private var placeholder: some View {
        DuoSurfaceLayout(surface: .placeholder, background: .clear) { _ in
            DetailPlaceholder(hasMacs: !directory.entries.isEmpty)
        }
    }

    #if GUEST_LINKS
    @ViewBuilder
    private var guestScreen: some View {
        if let guest = workspace.guest {
            // A new guest gets a fresh page.
            DesktopScreen(model: guest.model, web: guest.web).id(ObjectIdentifier(guest.web))
        }
    }
    #endif

    @ViewBuilder
    private func surfaceView(_ ref: SurfaceRef) -> some View {
        switch ref.kind {
        case .session:
            if let model = workspace.terminalModel(for: ref) { TerminalScreen(model: model) }
        case .desktop:
            if let desktop = workspace.desktop(for: ref) {
                DesktopScreen(model: desktop.model, web: desktop.web).id(workspace.desktopGeneration)
            }
        }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: WorkspaceModel.Sheet) -> some View {
        switch sheet {
        case .addMacs:
            AddMacsSheet(directory: directory) { workspace.settingsAfterAdd = true }
        case .settings:
            // The Duo section reads this window's posture.
            SettingsView(directory: directory) { workspace.afterSettings = $0 }.environment(posture)
        case .replace(let kind):
            // Replace mode: the stored credential stays until Tailscale accepts the new one.
            NavigationStack {
                CredentialForm(directory: directory, kind: kind, replacing: true, draft: AddMacsDraft()) {
                    workspace.presentedSheet = nil
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { workspace.presentedSheet = nil } }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationSizing(.form)
        case .setupHelp:
            NavigationStack {
                SetupHelpView(directory: directory, addMac: { leaveSheet(.addMacs) },
                              tryDemo: demoMode == nil ? nil : { leaveSheet(.demo) })
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Close") { workspace.presentedSheet = nil } }
                    }
            }
        #if GUEST_LINKS
        case .guestLink:
            if let guestLinks { GuestPasteSheet(guestLinks: guestLinks, workspace: workspace) }
        #endif
        }
    }

    /// Entering book shows both columns; leaving it restores the Phase 4 widths and visibility.
    private func bookChanged(_ book: Bool) {
        if book {
            columnsBeforeBook = columns
            columns = .all
            bookCheckPending = true
            checkBookSidebar()
        } else {
            bookCheckPending = false
            bookSidebarWidth = nil
            if let before = columnsBeforeBook { columns = before }
            columnsBeforeBook = nil
        }
    }

    /// Entering laptop mode shows the detail column alone; leaving it restores what the user had. Showing the sidebar
    /// from laptop mode flickers the mode out and back within a few milliseconds (the detail is laid out again), so a
    /// leave counts only once the mode stays out, and a return while still remembered collapses nothing.
    private func laptopChanged(_ laptop: Bool) {
        if laptop {
            guard columnsBeforeLaptop == nil else { return }
            columnsBeforeLaptop = columns
            columns = .detailOnly
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                guard posture.surfaceMode != .laptop, let before = columnsBeforeLaptop else { return }
                // Left into book: book keeps both columns and gives back these when it ends, not laptop's detail only.
                if columnsBeforeBook != nil { columnsBeforeBook = before } else { columns = before }
                columnsBeforeLaptop = nil
            }
        }
    }

    /// Once per entry into book (so it cannot oscillate): a sidebar edge that misses the fold is moved to it.
    /// shortcut: left-to-right only (the leading page is on the left); mirror for right-to-left if Portty localizes.
    private func checkBookSidebar() {
        guard bookCheckPending, sidebarEdge > 0, let fold = posture.rootArrangement.fold else { return }
        bookCheckPending = false
        if let width = Self.bookSidebarWidth(foldMinX: fold.minX, sidebarEdge: sidebarEdge,
                                             windowWidth: posture.reading.window.width) {
            bookSidebarWidth = width
        }
    }

    /// The book sidebar width that puts its edge at the fold, or nil to keep the Phase 4 widths: the edge is already
    /// there, or the fold (an OS value) would leave the sidebar or the detail column under the split view's 280 pt.
    static func bookSidebarWidth(foldMinX: CGFloat, sidebarEdge: CGFloat, windowWidth: CGFloat) -> CGFloat? {
        let gap = DuoLayout.foldGap
        guard !(foldMinX - 3 * gap ... foldMinX).contains(sidebarEdge) else { return nil }
        let width = foldMinX - gap
        return width >= 280 && width <= windowWidth - 280 ? width : nil
    }

    /// The sheet's onDismiss runs `next` once this sheet has gone, as Settings > Help does.
    private func leaveSheet(_ next: WorkspaceModel.AfterSettings) {
        workspace.afterSettings = next
        workspace.presentedSheet = nil
    }
}

#if DEBUG
/// `-uitest-split-half` (row X7): emulates iPhone Split View on the Duo inner display, which the Simulator cannot start.
/// The window's content gets the leading half when the window is wider than tall, else the top half, at compact width;
/// the posture reader inside WorkspaceRoot then reads regions and size classes in the half's space, as a real Split
/// View window would. Proves nothing about real Split View.
struct SplitHalfEmulation: ViewModifier {
    static let enabled = UITestArguments.current().contains("-uitest-split-half")

    func body(content: Content) -> some View {
        if Self.enabled {
            GeometryReader { proxy in
                let size = proxy.size
                // Two halves and a 1-point divider, like the system's fixed 50/50 split.
                let half = size.width > size.height
                    ? CGSize(width: (size.width - 1) / 2, height: size.height)
                    : CGSize(width: size.width, height: (size.height - 1) / 2)
                ZStack(alignment: .topLeading) {
                    Color(uiColor: .systemBackground)
                    content
                        .environment(\.horizontalSizeClass, .compact)
                        .frame(width: half.width, height: half.height)
                }
            }
            .ignoresSafeArea()
        } else {
            content
        }
    }
}
#endif

private extension View {
    /// UI-SPEC toast: glass capsule, bottom center of the detail column, 16 pt above the safe area.
    func toastOverlay(_ text: String?) -> some View {
        overlay(alignment: .bottom) {
            if let text {
                TerminalToast(text: text)
                    .accessibilityIdentifier("toast.text")
                    .padding(.bottom, 16)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: text)
    }
}
