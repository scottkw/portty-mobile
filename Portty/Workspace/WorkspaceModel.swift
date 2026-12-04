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

        var id: Self { self }
    }

    let directory: HostDirectory
    /// One per window: each window owns its own session models and their views (RESEARCH Pitfall 2).
    let store = TerminalSessionStore()
    private(set) var surface: SurfaceRef?
    var presentedSheet: Sheet?
    /// "Manage in Settings" in Add Macs: Settings opens once that sheet has gone.
    var settingsAfterAdd = false

    @ObservationIgnored private var didFirstRefresh = false
    @ObservationIgnored private var backgrounded = false
    /// Starts and stops run in order, so a quick A then B never leaves A running.
    @ObservationIgnored private var lifecycle: Task<Void, Never>?

    /// No side effects: SwiftUI may build and drop several of these before keeping one (`activate()` does the work).
    init(directory: HostDirectory, surface: SurfaceRef? = nil) {
        self.directory = directory
        self.surface = surface
    }

    /// The compact NavigationStack path: a view of `surface`, so writing the current value back does nothing.
    var compactPath: [SurfaceRef] {
        get { surface.map { [$0] } ?? [] }
        set {
            if let ref = newValue.last { open(ref) } else { clearSurface() }
        }
    }

    /// The window appeared: count it for network wakes and connect a restored surface. Safe to call again.
    func activate() {
        SceneRegistry.shared.register(self)
        // run() is idempotent and queued after any stop, so a stale isRunning can never leave it stopped.
        if let surface, let model = terminalModel(for: surface) { enqueue { await model.run() } }
    }

    /// Per window: a new window refreshes the shared directory once; a container rebuild never refreshes again.
    func refreshOnce() async {
        guard !didFirstRefresh else { return }
        didFirstRefresh = true
        await directory.refresh()
    }

    func open(_ ref: SurfaceRef) {
        guard ref != surface else { return }
        stopCurrent()
        surface = ref
        if let model = terminalModel(for: ref) { enqueue { await model.run() } }
    }

    /// Back to Macs: the placeholder at regular width, the list at compact width.
    func clearSurface() {
        guard surface != nil else { return }
        stopCurrent()
        surface = nil
    }

    /// The window is gone. Only the open surface runs (opening another stops it, eviction stops the rest).
    func close() {
        stopCurrent()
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

    func wake(_ signal: WakeSignal) {
        store.wakeAll(signal)
    }

    /// Per-scene phase (CONTEXT D-05): `.inactive` fires on every focus change in Split View and Stage Manager, so
    /// only the first `.active` after `.background` wakes the session.
    func scene(_ phase: ScenePhase) {
        switch phase {
        case .background: backgrounded = true
        case .active:
            if backgrounded {
                backgrounded = false
                wake(.foreground)
            }
        default: break
        }
    }

    private func stopCurrent() {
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
@MainActor
final class SceneRegistry {
    static let shared = SceneRegistry()

    private let models = NSHashTable<WorkspaceModel>.weakObjects()

    var all: [WorkspaceModel] { models.allObjects }
    var count: Int { all.count }

    func register(_ model: WorkspaceModel) {
        models.add(model)
    }

    func wakeAll(_ signal: WakeSignal) {
        for model in all { model.wake(signal) }
    }
}
