import Foundation
import Observation
import PorttyKit

enum ProbeState: Sendable {
    case checking
    case answered(MacProbe)
    /// The error as thrown by the backend; never rebuilt here.
    case failed(any Error)
}

struct HostEntry: Identifiable {
    let host: MacHost
    var probe: ProbeState
    var id: String { host.fqdn }
}

enum TypedHostError: Error, Equatable {
    case empty, invalid, duplicate
}

/// The Macs in the list. Typed names live in memory in this plan; later plans add the cache, the Tailscale
/// source and the host states behind this same API.
@MainActor @Observable
final class HostDirectory {
    private(set) var entries: [HostEntry] = []

    @ObservationIgnored private let makeBackend: @MainActor (MacHost) -> any MacBackend

    init(makeBackend: @escaping @MainActor (MacHost) -> any MacBackend) {
        self.makeBackend = makeBackend
    }

    static func live() -> HostDirectory {
        HostDirectory { LiveMacBackend(host: $0) }
    }

    func addTyped(_ raw: String) throws(TypedHostError) {
        let host: MacHost
        do {
            host = try MacHost(raw)
        } catch MacHostError.empty {
            throw .empty
        } catch {
            throw .invalid
        }
        guard !entries.contains(where: { $0.id == host.fqdn }) else { throw .duplicate }
        entries.append(HostEntry(host: host, probe: .checking))
        let backend = makeBackend(host)
        Task { apply(await Self.probe(backend), to: host.fqdn) }
    }

    /// Probes every Mac at once. Each entry updates in place as its own probe returns, so one slow Mac never
    /// holds up another and the list is never rebuilt.
    func refresh() async {
        let probes = entries.map { ($0.id, makeBackend($0.host)) }
        await withTaskGroup(of: (String, ProbeState).self) { group in
            for (id, backend) in probes {
                group.addTask { (id, await Self.probe(backend)) }
            }
            for await (id, state) in group { apply(state, to: id) }
        }
    }

    func backend(for host: MacHost) -> any MacBackend {
        makeBackend(host)
    }

    private nonisolated static func probe(_ backend: any MacBackend) async -> ProbeState {
        do {
            return .answered(try await backend.probe())
        } catch {
            return .failed(error)
        }
    }

    private func apply(_ state: ProbeState, to id: String) {
        // A refresh that was cancelled (the view went away) says nothing about the Mac.
        if case .failed(let error) = state, error is CancellationError { return }
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].probe = state
    }
}
