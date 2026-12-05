#if DEBUG
import Foundation
import PorttyKit

/// Debug-only scripted host directories for UI rows, picked with `-uitest-fixture <name>` read through
/// `UITestArguments.current()` (so a sticky quick-action relaunch keeps it). Nothing here reaches a network or the Keychain.
enum UITestFixture: String {
    case firstrunOffline = "firstrun-offline"
    case firstrunOnline = "firstrun-online"
    case firstrunOtherAccount = "firstrun-other-account"
    case firstrunNotPortty = "firstrun-not-portty"
    case firstrunNothingShared = "firstrun-nothing-shared"
    case firstrunReady = "firstrun-ready"
    case firstrunDesktopOnly = "firstrun-desktop-only"

    /// The set-up flag's own suite, cleared at every launch, so a UI row never marks the real app as set up.
    private static let defaultsSuite = "app.portty.mobile.uitest"

    /// The fixture after `-uitest-fixture`, nil when the argument is absent. An unknown name stops the launch.
    static func named(in arguments: [String]) -> UITestFixture? {
        guard let index = arguments.firstIndex(of: "-uitest-fixture") else { return nil }
        let name = arguments.dropFirst(index + 1).first ?? "(missing)"
        guard let fixture = UITestFixture(rawValue: name) else { fatalError("unknown -uitest-fixture \(name)") }
        return fixture
    }

    private var interfaceUp: Bool { self != .firstrunOffline }

    /// nil: no Mac in the list. Otherwise one typed Mac answering this.
    private var probe: Result<MacProbe, MacBackendError>? {
        let session = SessionMeta(id: "s1", name: "build", status: "running", url: "https://studio.uitest.invalid:7444/sessions/s1")
        return switch self {
        case .firstrunOffline, .firstrunOnline: nil
        case .firstrunOtherAccount: .failure(.otherAccount)
        case .firstrunNotPortty: .failure(.notPortty(status: 404))
        case .firstrunNothingShared: .success(MacProbe(sessions: [], desktopAlways: false))
        case .firstrunReady: .success(MacProbe(sessions: [session], desktopAlways: false))
        case .firstrunDesktopOnly: .success(MacProbe(sessions: [], desktopAlways: true))
        }
    }

    @MainActor func directory() -> HostDirectory {
        let up = interfaceUp
        let probe = probe
        let defaults = UserDefaults(suiteName: Self.defaultsSuite)!
        defaults.removePersistentDomain(forName: Self.defaultsSuite)
        let directory = HostDirectory(
            makeBackend: { _ in FixtureMacBackend(probe: probe ?? .failure(.unreachable(.timeout))) },
            credentialStore: InMemoryCredentialStore(),
            cacheFile: nil,
            makeDirectory: { _ in ScriptedTailscaleDirectory(devicesResult: .success([]), expiry: nil) },
            tailscaleInterfaceUp: { up },
            now: Date.init,
            calendar: .current,
            setupDefaults: defaults
        )
        if probe != nil { try! directory.addTyped("studio.uitest.invalid") }
        return directory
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
