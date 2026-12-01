import Foundation
import Network

/// Calls `onChange` on the main actor when the network path's status or interfaces change (a wake signal for the
/// terminal sessions, RESEARCH Pattern 11). Observes only; opens no connection. The first, initial update is ignored.
@MainActor
final class PathMonitor {
    private let monitor = NWPathMonitor()
    private let onChange: @MainActor () -> Void
    private var lastSignature: String?

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        monitor.pathUpdateHandler = { [weak self] path in
            let signature = "\(path.status) \(path.availableInterfaces.map(\.name).joined(separator: ","))"
            Task { @MainActor in self?.update(signature) }
        }
        monitor.start(queue: DispatchQueue(label: "app.portty.mobile.path-monitor"))
    }

    deinit { monitor.cancel() }

    private func update(_ signature: String) {
        defer { lastSignature = signature }
        guard let lastSignature, lastSignature != signature else { return }
        onChange()
    }
}
