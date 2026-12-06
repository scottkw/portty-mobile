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
    case deadendsTailscaleOff = "deadends-tailscale-off"
    /// An API key Tailscale rejects, plus a typed Mac that does not answer (the adjacency edge).
    case deadendsKeyExpired = "deadends-key-expired"
    /// An OAuth client, an empty device list, set up before.
    case deadendsNoMacFound = "deadends-no-mac-found"

    /// The set-up flag's own suite, cleared at every launch, so a UI row never marks the real app as set up.
    private static let defaultsSuite = "app.portty.mobile.uitest"

    /// The fixture after `-uitest-fixture`, nil when the argument is absent. An unknown name stops the launch.
    static func named(in arguments: [String]) -> UITestFixture? {
        guard let index = arguments.firstIndex(of: "-uitest-fixture") else { return nil }
        let name = arguments.dropFirst(index + 1).first ?? "(missing)"
        guard let fixture = UITestFixture(rawValue: name) else { fatalError("unknown -uitest-fixture \(name)") }
        return fixture
    }

    private var interfaceUp: Bool { self != .firstrunOffline && self != .deadendsTailscaleOff }

    private var setUp: Bool { [.deadends, .deadendsTailscaleOff, .deadendsKeyExpired, .deadendsNoMacFound].contains(self) }

    /// Placeholder secrets: nothing here reaches Tailscale.
    private var credential: StoredCredential? {
        switch self {
        case .deadendsKeyExpired: StoredCredential(credential: .apiKey("fixture-key"), expiresAt: nil, expirySource: nil)
        case .deadendsNoMacFound:
            StoredCredential(credential: .oauthClient(id: "fixture-client", secret: "fixture-secret"), expiresAt: nil, expirySource: nil)
        default: nil
        }
    }

    private var devices: Result<[TailscaleDevice], TailscaleDirectoryError> {
        self == .deadendsKeyExpired ? .failure(.credentialRejected) : .success([])
    }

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
        case .deadendsTailscaleOff: [("mac-off.uitest.invalid", .failure(.unreachable(.dns)))]
        case .deadendsKeyExpired: [("mac-unreachable.uitest.invalid", .failure(.unreachable(.timeout)))]
        case .deadendsNoMacFound: []
        }
    }

    @MainActor func directory() -> HostDirectory {
        let up = interfaceUp
        let devices = devices
        let credentials = InMemoryCredentialStore()
        if let credential { try! credentials.save(credential) }
        let macs = macs
        let probes = Dictionary(uniqueKeysWithValues: macs.map { ($0.fqdn, $0.probe) })
        let defaults = UserDefaults(suiteName: Self.defaultsSuite)!
        defaults.removePersistentDomain(forName: Self.defaultsSuite)
        if setUp { defaults.set(true, forKey: HostDirectory.setUpKey) }
        let directory = HostDirectory(
            makeBackend: { host in FixtureMacBackend(probe: probes[host.fqdn] ?? .failure(.unreachable(.timeout))) },
            credentialStore: credentials,
            cacheFile: nil,
            makeDirectory: { _ in ScriptedTailscaleDirectory(devicesResult: devices, expiry: nil) },
            tailscaleInterfaceUp: { up },
            now: Date.init,
            calendar: .current,
            setupDefaults: defaults
        )
        for mac in macs { try! directory.addTyped(mac.fqdn) }
        return directory
    }
}

#if GUEST_LINKS
/// `-uitest-guest <scenario,...>`: guest links open on a scripted share server playing those scenarios in order.
/// `fail401`, `fail403`, `fail429` and `unreachable` make the opens before them fail that way (plan 05-09).
enum UITestGuest {
    static let openFailures: [String: MacBackendError] = [
        "fail401": .handshakeRefused(status: 401, porttyMarker: true),
        "fail403": .handshakeRefused(status: 403, porttyMarker: true),
        "fail429": .handshakeRefused(status: 429, porttyMarker: true),
        "unreachable": .unreachable(.timeout),
    ]

    /// nil when the argument is absent. An unknown or missing name stops the launch.
    static func makeBackend(in arguments: [String]) -> ((GuestLink) throws -> any MacBackend)? {
        guard let index = arguments.firstIndex(of: "-uitest-guest") else { return nil }
        let names = (arguments.dropFirst(index + 1).first ?? "").split(separator: ",").map(String.init)
        guard !names.isEmpty else { fatalError("-uitest-guest needs scenario names") }
        let failures = names.compactMap { openFailures[$0] }
        let scenarios = names.filter { openFailures[$0] == nil }.map { name in
            guard let scenario = GuestScenario(rawValue: name) else { fatalError("unknown -uitest-guest \(name)") }
            return scenario
        }
        return { _ in
            ScriptedMacBackend(script: MacScript(
                probe: MacProbe(sessions: [], desktopAlways: false), sessionCaps: [:], desktopCap: nil,
                terminal: [], desktop: [], guest: scenarios, guestOpenFailures: failures))
        }
    }
}
#endif

#if GUEST_LINKS
/// Plan 05-10: plants the share extension's pending item before the UI loads, so rows can test the pending section
/// without driving another app's share sheet. `-uitest-pending-link <url>` saves that link (the test passes it, so no
/// host name enters app source); `-uitest-pending-corrupt` saves bytes that do not decode. Needs UI_SIGN=adhoc.
enum UITestPendingLink {
    static func plant(in arguments: [String]) {
        if let index = arguments.firstIndex(of: "-uitest-pending-link") {
            guard case .success(let link) = GuestLink.parse(arguments.dropFirst(index + 1).first ?? "") else {
                fatalError("-uitest-pending-link needs a valid guest link")
            }
            do { try GuestLinkStore().savePending(link) } catch { fatalError("-uitest-pending-link could not save") }
        }
        if arguments.contains("-uitest-pending-corrupt") {
            do { try GuestLinkStore().writePending(Data("not a link".utf8)) } catch { fatalError("-uitest-pending-corrupt could not save") }
        }
    }
}
#endif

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
