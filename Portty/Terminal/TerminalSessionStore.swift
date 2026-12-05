import Observation
import PorttyKit

/// Keeps up to four sessions alive in memory so reopening one shows its last screen at once while it reconnects with
/// its resume offset (CONN-03). Least recently used is dropped first. Memory only: nothing here is ever persisted.
@MainActor @Observable
final class TerminalSessionStore {
    /// RESEARCH Pattern 12; memory is measured on device in plan 02-13.
    let capacity = 4

    private struct Key: Hashable {
        let fqdn: String
        let sessionID: String
    }

    /// Least recently used first.
    @ObservationIgnored private var entries: [(key: Key, model: TerminalSessionModel)] = []

    var count: Int { entries.count }

    func model(for route: SessionRoute, makeBackend: () -> any MacBackend) -> TerminalSessionModel {
        let key = Key(fqdn: route.host.fqdn, sessionID: route.sessionID)
        if let index = entries.firstIndex(where: { $0.key == key }) {
            let entry = entries.remove(at: index)
            entries.append(entry)
            return entry.model
        }
        let model = TerminalSessionModel(route: route, backend: makeBackend())
        // Building the model's views can make SwiftUI re-render at once and ask for the same session; keep the model
        // that call stored, or the screen shows one model while another runs (seen restoring an iPad window).
        if let existing = entries.first(where: { $0.key == key })?.model { return existing }
        entries.append((key, model))
        if entries.count > capacity {
            let evicted = entries.removeFirst().model
            Task { await evicted.stop() }
        }
        return model
    }

    /// Read-only is known only for sessions opened in this process (the Mac's session list carries no permissions).
    /// Reads existing entries only; never creates a model or touches the LRU order.
    func isKnownReadOnly(fqdn: String, sessionID: String) -> Bool {
        entries.first { $0.key == Key(fqdn: fqdn, sessionID: sessionID) }?.model.isReadOnly ?? false
    }

    /// Stops every model the way eviction does and forgets them (Exit Demo: no demo connection outlives Demo Mode).
    func stopAll() {
        let models = entries.map(\.model)
        entries = []
        for model in models { Task { await model.stop() } }
    }

    /// Foreground or a network change: every running session reconnects or probes at once.
    func wakeAll(_ signal: WakeSignal) {
        for (_, model) in entries where model.isRunning {
            Task { await model.wake(signal) }
        }
    }
}
