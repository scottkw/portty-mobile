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
    /// Plan 05-06: one typed Mac per Mac-row dead end, set up before.
    case deadends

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

    private var setUp: Bool { self == .deadends }

    /// The typed Macs and what each answers; empty: no Mac in the list.
    private var macs: [(fqdn: String, probe: Result<MacProbe, MacBackendError>)] {
        let studio = "studio.uitest.invalid"
        let session = SessionMeta(id: "s1", name: "build", status: "running", url: "https://studio.uitest.invalid:7444/sessions/s1")
        return switch self {
        case .firstrunOffline, .firstrunOnline: []
        case .firstrunOtherAccount: [(studio, .failure(.otherAccount))]
        case .firstrunNotPortty: [(studio, .failure(.notPortty(status: 404)))]
        case .firstrunNothingShared: [(studio, .success(MacProbe(sessions: [], desktopAlways: false)))]
        case .firstrunReady: [(studio, .success(MacProbe(sessions: [session], desktopAlways: false)))]
        case .firstrunDesktopOnly: [(studio, .success(MacProbe(sessions: [], desktopAlways: true)))]
        case .deadends: [
            ("mac-unreachable.uitest.invalid", .failure(.unreachable(.timeout))),
            ("mac-other.uitest.invalid", .failure(.otherAccount)),
            ("mac-notportty.uitest.invalid", .failure(.notPortty(status: 404))),
            ("mac-nothing.uitest.invalid", .success(MacProbe(sessions: [], desktopAlways: false))),
        ]
        }
    }

    @MainActor func directory() -> HostDirectory {
        let up = interfaceUp
        let macs = macs
        let probes = Dictionary(uniqueKeysWithValues: macs.map { ($0.fqdn, $0.probe) })
        let defaults = UserDefaults(suiteName: Self.defaultsSuite)!
        defaults.removePersistentDomain(forName: Self.defaultsSuite)
        if setUp { defaults.set(true, forKey: HostDirectory.setUpKey) }
        let directory = HostDirectory(
            makeBackend: { host in FixtureMacBackend(probe: probes[host.fqdn] ?? .failure(.unreachable(.timeout))) },
            credentialStore: InMemoryCredentialStore(),
            cacheFile: nil,
            makeDirectory: { _ in ScriptedTailscaleDirectory(devicesResult: .success([]), expiry: nil) },
            tailscaleInterfaceUp: { up },
            now: Date.init,
            calendar: .current,
            setupDefaults: defaults
        )
        for mac in macs { try! directory.addTyped(mac.fqdn) }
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
