#if DEBUG
import Foundation
import PorttyKit

/// Debug-only scripted host directories for UI rows, picked with `-uitest-fixture <name>` read through
/// `UITestArguments.current()` (so a sticky quick-action relaunch keeps it). Nothing here reaches a network or the Keychain.
enum UITestFixture: String {
    case firstrunOffline = "firstrun-offline"
    case firstrunOnline = "firstrun-online"

    /// The fixture after `-uitest-fixture`, nil when the argument is absent. An unknown name stops the launch.
    static func named(in arguments: [String]) -> UITestFixture? {
        guard let index = arguments.firstIndex(of: "-uitest-fixture") else { return nil }
        let name = arguments.dropFirst(index + 1).first ?? "(missing)"
        guard let fixture = UITestFixture(rawValue: name) else { fatalError("unknown -uitest-fixture \(name)") }
        return fixture
    }

    private var interfaceUp: Bool { self != .firstrunOffline }

    @MainActor func directory() -> HostDirectory {
        let up = interfaceUp
        return HostDirectory(
            makeBackend: { _ in FixtureMacBackend(probe: .failure(.unreachable(.timeout))) },
            credentialStore: InMemoryCredentialStore(),
            cacheFile: nil,
            makeDirectory: { _ in ScriptedTailscaleDirectory(devicesResult: .success([]), expiry: nil) },
            tailscaleInterfaceUp: { up },
            now: Date.init,
            calendar: .current
        )
    }
}

/// Answers every probe with one configured result; nothing else is scripted.
private struct FixtureMacBackend: MacBackend {
    let probe: Result<MacProbe, MacBackendError>

    func probe() async throws -> MacProbe { try probe.get() }
    func mintSessionCap(sessionID: String) async throws -> Capability { throw MacBackendError.unsupported("fixture") }
    func mintDesktopCap() async throws -> Capability { throw MacBackendError.unsupported("fixture") }
    func openTerminal(sessionID: String, cap: Capability, resume: UInt64?) async throws -> any WireConnection {
        throw MacBackendError.unsupported("fixture")
    }
    func openDesktopSignal(cap: Capability) async throws -> any WireConnection { throw MacBackendError.unsupported("fixture") }
}
#endif
