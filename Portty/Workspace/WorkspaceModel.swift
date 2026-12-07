import Foundation
import Observation
import PorttyKit
import SwiftUI

/// One window's state (CONTEXT D-01, D-02, D-05): the open surface, its own session store and the connection
/// lifetime. Views never start or stop a connection, so a size-class swap that rebuilds the container keeps the
/// session and its socket (RESEARCH Pitfall 3). Nothing here is written to disk; the scene value carries the surface.
@MainActor @Observable
final class WorkspaceModel {
    enum Sheet: Hashable, Identifiable {
        case addMacs, settings
        case replace(TailscaleCredential.Kind)
        /// From "No online Macs found" (plan 05-06): the window's one sheet, so a size-class swap keeps it.
        case setupHelp
        #if GUEST_LINKS
        case guestLink
        #endif

        var id: Self { self }
    }

    let directory: HostDirectory
    /// The window's nonce (WindowValue.id): a new-window request checks that this window connected.
    let windowID: UUID
    /// One per window: each window owns its own session models and their views (RESEARCH Pitfall 2).
    let store = TerminalSessionStore()

    /// A desktop's connection and its web view (the bundled viewer page). The window owns both, so a container swap
    /// re-parents the same page and its peer connection instead of reconnecting (RESEARCH Pitfall 3).
    struct DesktopHandle {
        let ref: SurfaceRef
        let model: DesktopSessionModel
        let web: ViewerWebHost
    }
    private(set) var surface: SurfaceRef?
    var presentedSheet: Sheet?
    /// "Manage in Settings" in Add Macs: Settings opens once that sheet has gone.
    var settingsAfterAdd = false
    /// What Settings > Help or the Setup Help sheet asked for, run once that sheet has gone (one sheet at a time).
    enum AfterSettings { case addMacs, demo }
    @ObservationIgnored var afterSettings: AfterSettings?
    /// A bottom toast in the detail column, for example a refused new window.
    private(set) var toast: String?

    @ObservationIgnored private var didFirstRefresh = false
    @ObservationIgnored private var backgrounded = false
    /// Starts and stops run in order, so a quick A then B never leaves A running.
    @ObservationIgnored private var lifecycle: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    /// Launch surface, history and quick actions; nil in tests that do not exercise them.
    @ObservationIgnored private let router: AppRouter?
    @ObservationIgnored private var started = false
    /// The open desktop. After Back to Macs it stays, stopped and torn down, only so a popping screen still draws.
    @ObservationIgnored private var desktop: DesktopHandle?
    /// Bumped when a window that reappears after `close()` rebuilds its torn-down desktop; the view's identity, so the
    /// new page replaces the blank one.
    private(set) var desktopGeneration = 0
    @ObservationIgnored private var closed = false

    #if GUEST_LINKS
    /// Someone else's shared desktop (plan 05-07). Memory only: never a SurfaceRef, the scene value, launch history or
    /// quick actions, so the link's token never reaches scene storage (SurfaceRef.swift:3-5; CONTEXT D-11).
    struct GuestHandle {
        let link: GuestLink
        let model: DesktopSessionModel
        let web: ViewerWebHost
    }
    private(set) var guest: GuestHandle?

    /// Clears this window's own surface (so its scene value holds none) and shows the guest desktop instead.
    func openGuest(_ link: GuestLink, backend: any MacBackend) throws {
        let host = try MacHost(link.host)
        closeGuest()
        clearSurface()
        let model = Self.makeDesktopModel(host: host, backend: backend, mode: .guest(link))
        guest = GuestHandle(link: link, model: model, web: ViewerWebHost(model: model))
    }

    /// Back, Back to Macs, another surface or the window closing: the same teardown `stopCurrent()` does for a desktop.
    func closeGuest() {
        guard let guest else { return }
        guest.web.tearDown()
        enqueue { await guest.model.stop() }
        self.guest = nil
    }
    #endif

    /// No side effects: SwiftUI may build and drop several of these before keeping one (`activate()` does the work).
    /// With a router the window starts on its launch surface (CONTEXT D-18), so the compact stack shows it at once
    /// with no push and Back returns to the list.
    init(directory: HostDirectory, surface: SurfaceRef? = nil, windowID: UUID = UUID(), router: AppRouter? = nil) {
        self.directory = directory
        self.surface = router.map { $0.launchSurface(windowID: windowID, restored: surface) } ?? surface
        self.windowID = windowID
        self.router = router
    }

    func showToast(_ text: String, for duration: Duration) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    /// One screen pushed on the compact stack. The guest is in the path too: popping a surface and pushing a separate
    /// `isPresented` destination in one update dropped the guest or crashed SwiftUI's NavigationStack.
    enum CompactRoute: Hashable {
        case surface(SurfaceRef)
        #if GUEST_LINKS
        /// No link: the token stays on the handle.
        case guest
        #endif
    }

    /// The compact NavigationStack path: a view of `surface` (or the guest), so writing the current value back does
    /// nothing. Every change is one path replacement.
    var compactPath: [CompactRoute] {
        get {
            #if GUEST_LINKS
            if guest != nil { return [.guest] }
            #endif
            return surface.map { [.surface($0)] } ?? []
        }
        set {
            guard newValue != compactPath else { return }
            switch newValue.last {
            case .surface(let ref)?: open(ref)
            case nil: clearSurface()
            #if GUEST_LINKS
            case .guest?: break  // Only openGuest shows a guest.
            #endif
            }
        }
    }

    /// The window appeared: count it for network wakes and connect a restored surface. Safe to call again.
    func activate() {
        SceneRegistry.shared.register(self)
        if !started {
            started = true
            router?.windowStarted(windowID, surface: surface)
        }
        // close() tore the desktop's page down for good: the reappearing window connects a fresh one.
        if closed, case .desktop? = surface?.kind {
            desktop = nil
            desktopGeneration += 1
        }
        closed = false
        // run() is idempotent and queued after any stop, so a stale isRunning can never leave it stopped.
        if let surface, let model = terminalModel(for: surface) { enqueue { await model.run() } }
    }

    /// Per window: a new window refreshes the shared directory once; a container rebuild never refreshes again.
    func refreshOnce() async {
        guard !didFirstRefresh else { return }
        didFirstRefresh = true
        await directory.refresh()
        // A list rebuilt mid-refresh cancels it; the next appearance tries again, or the Macs stay on Checking...
        if Task.isCancelled { didFirstRefresh = false }
    }

    struct WindowTitle: Equatable {
        var title: String
        var subtitle: String?
    }

    /// UI-SPEC: Stage Manager and the app switcher label each window by what it shows.
    var windowTitle: WindowTitle {
        #if GUEST_LINKS
        // A guest desktop clears surface (05-REVIEW IN-05). The short name only, never the host or the token.
        if let guest { return WindowTitle(title: "Desktop", subtitle: guest.link.displayName) }
        #endif
        guard let surface else { return WindowTitle(title: "Macs", subtitle: nil) }
        switch surface.kind {
        case .desktop: return WindowTitle(title: "Desktop", subtitle: surface.host.displayName)
        case .session: return WindowTitle(title: sessionRoute(for: surface)?.sessionName ?? "", subtitle: surface.host.displayName)
        }
    }

    /// The window's scene, once its view is in a window (the quick-action router and lock covers use it later).
    @ObservationIgnored weak var windowScene: UIWindowScene?

    /// A dropped row (untrusted input, T-04-04): only this app's type, and only a payload SurfaceRef accepts.
    func open(activity: NSUserActivity) {
        guard activity.activityType == WindowOpener.activityType,
              let data = activity.userInfo?["surface"] as? Data,
              let ref = SurfaceRef.decode(data) else { return }
        open(ref)
    }

    func open(_ ref: SurfaceRef) {
        #if GUEST_LINKS
        closeGuest()
        #endif
        guard ref != surface else { return }
        stopCurrent()
        desktop = nil
        surface = ref
        router?.recordOpened(ref)
        if let model = terminalModel(for: ref) { enqueue { await model.run() } }
    }

    /// Back to Macs: the placeholder at regular width, the list at compact width.
    func clearSurface() {
        #if GUEST_LINKS
        closeGuest()
        #endif
        guard surface != nil else { return }
        stopCurrent()
        surface = nil
        router?.recordReturnedToList()
    }

    /// The window is gone. Only the open surface runs (opening another stops it, eviction stops the rest).
    func close() {
        #if GUEST_LINKS
        closeGuest()
        #endif
        stopCurrent()
        closed = true
        SceneRegistry.shared.changed()
    }

    /// Terminal menu commands are enabled only while this window shows a session.
    var hasTerminalSurface: Bool {
        if case .session = surface?.kind { true } else { false }
    }

    /// Find in Scrollback (Cmd+F) for the open terminal; nothing for a desktop or no surface.
    func requestFind() {
        openTerminalModel?.requestFind()
    }

    /// Font shortcuts (Cmd+Plus, Cmd+Minus, Cmd+0): the overflow-menu rule, a local size that never claims (TERM-05).
    func adjustFont(_ delta: Int) {
        openTerminalModel?.adjustFontSize(delta)
    }

    func resetFont() {
        openTerminalModel?.resetFontSize()
    }

    // MARK: Go menu (CONTEXT D-12)

    var sidebarItems: [SidebarItem] { SidebarOrder.items(entries: directory.entries) }

    /// Cmd+1...Cmd+9: `index` is zero-based; a row past the end does nothing.
    func openSidebarItem(_ index: Int) {
        let items = sidebarItems
        guard items.indices.contains(index) else { return }
        open(items[index].surface)
    }

    func selectNextItem() {
        if let ref = SidebarOrder.neighbour(of: surface, in: sidebarItems, forward: true) { open(ref) }
    }

    func selectPreviousItem() {
        if let ref = SidebarOrder.neighbour(of: surface, in: sidebarItems, forward: false) { open(ref) }
    }

    /// The title of Go item `n` (one-based, as in Cmd+n); "Item n" when the sidebar has no nth row.
    func goItemTitle(_ n: Int) -> String {
        let items = sidebarItems
        return items.indices.contains(n - 1) ? items[n - 1].goTitle : "Item \(n)"
    }

    private var openTerminalModel: TerminalSessionModel? {
        guard hasTerminalSurface, let surface else { return nil }
        return terminalModel(for: surface)
    }

    /// Nil for a desktop. The store keeps the model, so the same instance (and its view) comes back every time.
    func terminalModel(for ref: SurfaceRef) -> TerminalSessionModel? {
        guard let route = sessionRoute(for: ref) else { return nil }
        return store.model(for: route, makeBackend: { [directory] in directory.backend(for: ref.host) })
    }

    /// The name comes from the cached list; a restored window whose Mac is not listed yet shows the session id.
    func sessionRoute(for ref: SurfaceRef) -> SessionRoute? {
        guard case .session(let id) = ref.kind else { return nil }
        let cached = directory.entries.first { $0.id == ref.host.fqdn }?.sessions.first { $0.id == id }
        return SessionRoute(host: ref.host, sessionID: id, sessionName: cached?.name ?? id)
    }

    /// The one way a desktop connection is built, so the live test runs the window's own path. Demo Mode's desktop is the
    /// page's drawn sample desktop over the demo directory's scripted backend (CONTEXT D-09).
    static func makeDesktopModel(host: MacHost, directory: HostDirectory) -> DesktopSessionModel {
        makeDesktopModel(host: host, backend: directory.backend(for: host), mode: directory.isDemo ? .demo : .own)
    }

    static func makeDesktopModel(host: MacHost, backend: any MacBackend, mode: DesktopMode) -> DesktopSessionModel {
        DesktopSessionModel(host: host, backend: backend, mode: mode)
    }

    /// The desktop and its web view for the shown desktop, made on first use (a restored surface or `open`). A stale ref
    /// gets the stopped handle it had, or nil: a screen popping away never starts a connection.
    func desktop(for ref: SurfaceRef) -> DesktopHandle? {
        guard case .desktop = ref.kind else { return nil }
        if let desktop, desktop.ref == ref { return desktop }
        guard ref == surface else { return nil }
        let model = Self.makeDesktopModel(host: ref.host, directory: directory)
        let handle = DesktopHandle(ref: ref, model: model, web: ViewerWebHost(model: model))
        desktop = handle
        return handle
    }

    /// The running desktop, if this window shows one (never the stale handle kept after Back to Macs).
    private var shownDesktop: DesktopSessionModel? {
        guard let desktop, desktop.ref == surface else { return nil }
        return desktop.model
    }

    func wake(_ signal: WakeSignal) {
        store.wakeAll(signal)
        shownDesktop?.wake(signal)
        #if GUEST_LINKS
        guest?.model.wake(signal)
        #endif
    }

    /// Per-scene phase (CONTEXT D-05): `.inactive` fires on every focus change in Split View and Stage Manager, so
    /// only the first `.active` after `.background` wakes the session.
    func scene(_ phase: ScenePhase) {
        switch phase {
        case .background:
            backgrounded = true
            // Phase 3's suspend: the page closes its peer connection, so the Mac stops encoding.
            shownDesktop?.scene(.background)
            #if GUEST_LINKS
            guest?.model.scene(.background)
            #endif
        case .active:
            if backgrounded {
                backgrounded = false
                store.wakeAll(.foreground)
                // Resumes the suspended page with a fresh client.
                shownDesktop?.scene(.active)
                #if GUEST_LINKS
                guest?.model.scene(.active)
                #endif
            }
        default: break
        }
    }

    private func stopCurrent() {
        if let model = shownDesktop, let web = desktop?.web {
            // Ends the page and frees the handler the content controller retains (Pitfall 15).
            web.tearDown()
            enqueue { await model.stop() }
        }
        guard let surface, let model = terminalModel(for: surface) else { return }
        enqueue { await model.stop() }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = lifecycle
        lifecycle = Task {
            await previous?.value
            await work()
        }
    }
}

/// Every live window, held weakly, so the one app-wide network monitor reaches each window's sessions.
@MainActor @Observable
final class SceneRegistry {
    static let shared = SceneRegistry()

    @ObservationIgnored private let models = NSHashTable<WorkspaceModel>.weakObjects()
    /// Observed stand-in for the weak table, which Observation cannot see: bumped when a window comes or closes.
    private var revision = 0

    var all: [WorkspaceModel] {
        _ = revision
        return models.allObjects
    }
    var count: Int { all.count }

    func contains(windowID: UUID) -> Bool {
        all.contains { $0.windowID == windowID }
    }

    func register(_ model: WorkspaceModel) {
        models.add(model)
        revision += 1
    }

    func changed() {
        revision += 1
    }

    func wakeAll(_ signal: WakeSignal) {
        for model in all { model.wake(signal) }
    }
}
