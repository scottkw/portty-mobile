import Foundation

/// Joins concurrent capability mints for the same Mac and surface into one request (CONTEXT D-02), so a Stage
/// Manager restore of several windows does not POST the same mint several times. Nothing is cached: the entry goes
/// the moment its request finishes, so every later connect mints again (CONN-04; caps live in memory only).
public actor CapabilityBroker {
    public static let shared = CapabilityBroker()

    public struct MintKey: Hashable, Sendable {
        public enum Surface: Hashable, Sendable {
            case session(String)
            case desktop
        }

        public let host: String
        public let surface: Surface

        public init(host: String, surface: Surface) {
            self.host = host
            self.surface = surface
        }
    }

    private var inFlight: [MintKey: Task<Capability, Error>] = [:]

    public init() {}

    public func mint(key: MintKey, _ make: @escaping @Sendable () async throws -> Capability) async throws -> Capability {
        if let flight = inFlight[key] { return try await flight.value }
        let flight = Task {
            // Runs on this actor, so the entry is gone before any waiter sees the result: a caller arriving later
            // starts its own mint instead of reusing this capability.
            defer { inFlight[key] = nil }
            return try await make()
        }
        inFlight[key] = flight
        return try await flight.value
    }
}

/// A MacBackend whose capability mints go through the broker; every other call reaches `inner` unchanged.
public struct BrokeredMacBackend: MacBackend {
    public let inner: any MacBackend
    public let host: MacHost
    public let broker: CapabilityBroker

    public init(inner: any MacBackend, host: MacHost, broker: CapabilityBroker) {
        self.inner = inner
        self.host = host
        self.broker = broker
    }

    public func mintSessionCap(sessionID: String) async throws -> Capability {
        try await broker.mint(key: .init(host: host.fqdn, surface: .session(sessionID))) { [inner] in
            try await inner.mintSessionCap(sessionID: sessionID)
        }
    }

    public func mintDesktopCap() async throws -> Capability {
        try await broker.mint(key: .init(host: host.fqdn, surface: .desktop)) { [inner] in
            try await inner.mintDesktopCap()
        }
    }

    public func probe() async throws -> MacProbe { try await inner.probe() }

    public func openTerminal(sessionID: String, cap: Capability, resume: UInt64?) async throws -> any WireConnection {
        try await inner.openTerminal(sessionID: sessionID, cap: cap, resume: resume)
    }

    public func openDesktopSignal(cap: Capability) async throws -> any WireConnection {
        try await inner.openDesktopSignal(cap: cap)
    }

    public func sessionInfo(sessionID: String, cap: Capability) async throws -> SessionInfo {
        try await inner.sessionInfo(sessionID: sessionID, cap: cap)
    }

    public func pluginConfig(cap: Capability) async throws -> TerminalFont? {
        try await inner.pluginConfig(cap: cap)
    }
}
