import Foundation

/// Demo Mode's built-in Macs (STORE-03, CONTEXT D-06): demo-studio (Ready, desktop on, sessions build, shell and
/// server) and demo-laptop (Nothing shared). Names use the reserved .invalid domain, so no real host enters source.
public enum DemoMac {
    public static let studio = "demo-studio.demo.invalid"
    public static let laptop = "demo-laptop.demo.invalid"

    public static let directory = ScriptedTailscaleDirectory(
        devicesResult: .success([studio, laptop].map {
            TailscaleDevice(name: $0, os: "macOS", tags: [], isExternal: false, connectedToControl: true)
        }),
        expiry: nil
    )

    /// Any host other than demo-studio answers like demo-laptop, so nothing in Demo Mode can reach a real Mac.
    public static func backend(for host: MacHost) -> any MacBackend {
        DemoMacBackend(script: host.fqdn == studio ? studioScript : laptopScript)
    }

    static let studioScript: MacScript = {
        let sessions = DemoSession.allCases.map(\.rawValue)
        return MacScript(
            probe: MacProbe(
                sessions: sessions.map {
                    SessionMeta(id: $0, name: $0, status: "running", url: "https://\(studio):\(MacHost.port)/sessions/\($0)")
                },
                desktopAlways: true
            ),
            sessionCaps: Dictionary(uniqueKeysWithValues: sessions.map { ($0, "DEMO-SESSION-CAP-\($0)") }),
            desktopCap: "DEMO-DESKTOP-CAP",
            terminal: [],
            // shortcut: the scripted desktop hello until plan 05-03 gives demo-studio its demo desktop.
            desktop: MacScript.demo.desktop,
            sessionInfo: Dictionary(uniqueKeysWithValues: sessions.map {
                ($0, SessionInfo(id: $0, name: $0, status: "running", hostname: "demo-studio",
                                 perms: $0 == DemoSession.server.rawValue ? "read" : "read,write"))
            })
        )
    }()

    static let laptopScript = MacScript(
        probe: MacProbe(sessions: [], desktopAlways: false),
        sessionCaps: [:], desktopCap: nil, terminal: [], desktop: []
    )
}

/// A ScriptedMacBackend whose terminal is a `DemoShellConnection` per session instead of the script's one shared
/// step list (composition: MacScript.demo and ScriptedMacBackend stay as Diagnostics and the Kit tests use them).
public struct DemoMacBackend: MacBackend {
    private let scripted: ScriptedMacBackend
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date

    public init(script: MacScript, clock: any Clock<Duration> = ContinuousClock(),
                now: @escaping @Sendable () -> Date = Date.init) {
        scripted = ScriptedMacBackend(script: script)
        self.clock = clock
        self.now = now
    }

    public func probe() async throws -> MacProbe { try await scripted.probe() }
    public func mintSessionCap(sessionID: String) async throws -> Capability {
        try await scripted.mintSessionCap(sessionID: sessionID)
    }
    public func mintDesktopCap() async throws -> Capability { try await scripted.mintDesktopCap() }
    public func openDesktopSignal(cap: Capability) async throws -> any WireConnection {
        try await scripted.openDesktopSignal(cap: cap)
    }
    public func sessionInfo(sessionID: String, cap: Capability) async throws -> SessionInfo {
        try await scripted.sessionInfo(sessionID: sessionID, cap: cap)
    }
    public func pluginConfig(cap: Capability) async throws -> TerminalFont? { try await scripted.pluginConfig(cap: cap) }

    public func openTerminal(sessionID: String, cap: Capability, resume: UInt64?) async throws -> any WireConnection {
        // The scripted capability check: notShared for an unknown session, 403 for a wrong cap.
        _ = try await scripted.sessionInfo(sessionID: sessionID, cap: cap)
        guard let kind = DemoSession(rawValue: sessionID) else { throw MacBackendError.notShared }
        // Every dial replays in full, so a resume shows the opening screen again.
        return await DemoShellConnection(kind: kind, clock: clock, now: now).started()
    }
}
