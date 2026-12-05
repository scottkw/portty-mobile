import Foundation
import Synchronization

/// One step of a scripted conversation. `server` and `close` play without waiting; `expectClient`
/// suspends the script until the app sends a message and fails the stream when the predicate says no.
public enum ScriptStep: Sendable {
    case server(WireMessage)
    case expectClient(String, @Sendable (WireMessage) -> Bool)
    /// Takes the next client message and answers with what the closure returns; nil fails it like `expectClient`.
    case respond(String, @Sendable (WireMessage) -> [WireMessage]?)
    case close(code: Int, reason: String)
}

public enum ScriptError: Error, Equatable {
    case unexpectedClientMessage(String)
}

/// A fake Mac: what it answers to each MacBackend call. Ships in the app (Phase 5 Demo Mode reuses it).
public struct MacScript: Sendable {
    public var probe: MacProbe
    public var probeDelay: Duration
    public var sessionCaps: [String: String]
    public var desktopCap: String?
    public var terminal: [ScriptStep]
    public var desktop: [ScriptStep]
    /// Answers to `sessionInfo`; an id without an entry gets a writable default built from the probe session.
    public var sessionInfo: [String: SessionInfo]
    public var terminalFont: TerminalFont?
    /// Thrown by `openDesktopSignal`, one per call in order, before the capability check; then opens play normally.
    public var desktopOpenFailures: [MacBackendError]
    /// Slept by `mintDesktopCap`, one per call in order; later calls answer at once.
    public var desktopMintDelays: [Duration]
    /// Played by `openGuestSignal`, one per open (the last repeats); empty means the script has no guest share.
    public var guest: [GuestScenario]
    /// Thrown by `openGuestSignal`, one per call in order, before any scenario plays.
    public var guestOpenFailures: [MacBackendError]
    public var guestCheckResult: GuestCheckResult

    public init(
        probe: MacProbe,
        probeDelay: Duration = .zero,
        sessionCaps: [String: String],
        desktopCap: String?,
        terminal: [ScriptStep],
        desktop: [ScriptStep],
        sessionInfo: [String: SessionInfo] = [:],
        terminalFont: TerminalFont? = nil,
        desktopOpenFailures: [MacBackendError] = [],
        desktopMintDelays: [Duration] = [],
        guest: [GuestScenario] = [],
        guestOpenFailures: [MacBackendError] = [],
        guestCheckResult: GuestCheckResult = .ok
    ) {
        self.probe = probe
        self.probeDelay = probeDelay
        self.sessionCaps = sessionCaps
        self.desktopCap = desktopCap
        self.terminal = terminal
        self.desktop = desktop
        self.sessionInfo = sessionInfo
        self.terminalFont = terminalFont
        self.desktopOpenFailures = desktopOpenFailures
        self.desktopMintDelays = desktopMintDelays
        self.guest = guest
        self.guestOpenFailures = guestOpenFailures
        self.guestCheckResult = guestCheckResult
    }

    private static func json(_ prefix: UInt8, _ body: String) -> WireMessage {
        .binary(Data([prefix]) + Data(body.utf8))
    }

    /// Hand-written from the join sequence and desktop handshake in 01-RESEARCH (Wire Format C and D).
    /// The session url uses the reserved .invalid domain so no real host name enters source.
    public static let demo = MacScript(
        probe: MacProbe(
            sessions: [SessionMeta(id: "demo", name: "demo", status: "running", url: "https://demo.invalid:7444/sessions/demo")],
            desktopAlways: true
        ),
        sessionCaps: ["demo": "SCRIPTED-SESSION-CAP-7f3a"],
        desktopCap: "SCRIPTED-DESKTOP-CAP-91c2",
        terminal: [
            .server(.binary(Data([0x02, 0x00, 0x50, 0x00, 0x18]))),
            .server(json(0x20, #"{"replay":"full"}"#)),
            .server(.binary(Data([0x01]) + Data("demo$ ".utf8))),
            .server(json(0x20, #"{"offset":7}"#)),
            .expectClient("ping", { $0 == .binary(Data([0x12])) }),
            .server(.binary(Data([0x04]))),
            .expectClient("ping", { $0 == .binary(Data([0x12])) }),
            .server(.binary(Data([0x04]))),
        ],
        desktop: [
            .expectClient("hello", isClientHello),
            .server(.text(#"{"type":"hello","v":1,"viewer":"0123456789abcdef","caps":{"video":1,"input":1},"rights":{"control":true,"clipboard":true,"surface":true},"version":"scripted"}"#)),
        ]
    )
}

private let isClientHello: @Sendable (WireMessage) -> Bool = { message in
    guard case .text(let text) = message else { return false }
    do {
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
        guard let fields = object as? [String: Any] else { return false }
        return fields["type"] as? String == "hello" && fields["v"] as? Int == 1
    } catch {
        return false
    }
}

public struct ScriptedMacBackend: MacBackend {
    private let script: MacScript
    private let desktopOpens = Counter()
    private let desktopMints = Counter()
    private let desktopCloses = Counter()
    private let guestOpens = Counter()
    private let guestHellos = Counter()
    private let guestChecks = Counter()
    private let clock: any Clock<Duration>

    /// How many times `openDesktopSignal` was called, failures included.
    public var desktopOpenCount: Int { desktopOpens.value }
    /// How many times `mintDesktopCap` was called.
    public var desktopMintCount: Int { desktopMints.value }
    /// How many times the app called close on a desktop connection.
    public var desktopCloseCount: Int { desktopCloses.value }
    /// How many times `openGuestSignal` was called, failures included.
    public var guestOpenCount: Int { guestOpens.value }
    /// How many viewer hellos the guest share server received.
    public var guestHelloCount: Int { guestHellos.value }
    /// How many times `guestCheck` was called.
    public var guestCheckCount: Int { guestChecks.value }

    /// `clock` paces the guest scenarios' pauses.
    public init(script: MacScript, clock: any Clock<Duration> = ContinuousClock()) {
        self.script = script
        self.clock = clock
    }

    public func probe() async throws -> MacProbe {
        try await Task.sleep(for: script.probeDelay)
        return script.probe
    }

    public func mintSessionCap(sessionID: String) async throws -> Capability {
        guard let token = script.sessionCaps[sessionID] else { throw MacBackendError.notShared }
        return Capability(token: token)
    }

    public func mintDesktopCap() async throws -> Capability {
        let index = desktopMints.next()
        if index < script.desktopMintDelays.count { try await Task.sleep(for: script.desktopMintDelays[index]) }
        guard let token = script.desktopCap else { throw MacBackendError.desktopOff }
        return Capability(token: token)
    }

    public func openTerminal(sessionID: String, cap: Capability, resume: UInt64?) async throws -> any WireConnection {
        guard script.sessionCaps[sessionID] == cap.token else {
            throw MacBackendError.handshakeRefused(status: 403, porttyMarker: true)
        }
        return await ScriptedConnection(steps: script.terminal).started()
    }

    public func sessionInfo(sessionID: String, cap: Capability) async throws -> SessionInfo {
        guard let expected = script.sessionCaps[sessionID] else { throw MacBackendError.notShared }
        guard expected == cap.token else {
            throw MacBackendError.handshakeRefused(status: 403, porttyMarker: true)
        }
        if let scripted = script.sessionInfo[sessionID] { return scripted }
        guard let session = script.probe.sessions.first(where: { $0.id == sessionID }) else { throw MacBackendError.notShared }
        return SessionInfo(id: session.id, name: session.name, status: session.status, hostname: "scripted", perms: "read,write")
    }

    public func pluginConfig(cap: Capability) async throws -> TerminalFont? {
        script.terminalFont
    }

    public func openDesktopSignal(cap: Capability) async throws -> any WireConnection {
        let index = desktopOpens.next()
        if index < script.desktopOpenFailures.count { throw script.desktopOpenFailures[index] }
        guard script.desktopCap == cap.token else {
            throw MacBackendError.handshakeRefused(status: 403, porttyMarker: true)
        }
        return await ScriptedConnection(steps: script.desktop, closes: desktopCloses).started()
    }

    public func openGuestSignal(link: GuestLink) async throws -> any WireConnection {
        let index = guestOpens.next()
        if index < script.guestOpenFailures.count { throw script.guestOpenFailures[index] }
        guard let last = script.guest.last else { throw MacBackendError.unsupported("openGuestSignal") }
        let played = index - script.guestOpenFailures.count
        let scenario = played < script.guest.count ? script.guest[played] : last
        return ScriptedGuestConnection(steps: scenario.steps, clock: clock, hellos: guestHellos)
    }

    public func guestCheck(link: GuestLink) async throws -> GuestCheckResult {
        _ = guestChecks.next()
        return script.guestCheckResult
    }
}

final class Counter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }

    /// Returns the count before this call.
    func next() -> Int {
        count.withLock { value in
            defer { value += 1 }
            return value
        }
    }
}

private actor ScriptedConnection: WireConnection {
    nonisolated let events: AsyncThrowingStream<WireEvent, Error>
    private let continuation: AsyncThrowingStream<WireEvent, Error>.Continuation
    private var steps: [ScriptStep]
    private var closed = false
    private let closes: Counter?

    init(steps: [ScriptStep], closes: Counter? = nil) {
        self.closes = closes
        let (stream, continuation) = AsyncThrowingStream<WireEvent, Error>.makeStream()
        self.events = stream
        self.continuation = continuation
        self.steps = steps
        // The consumer cancelling or dropping the stream closes the connection.
        continuation.onTermination = { [weak self] _ in
            Task { await self?.terminated() }
        }
    }

    /// Plays the opening server steps (an actor init cannot run isolated code).
    func started() -> Self {
        advance()
        return self
    }

    /// Plays steps until the script needs the client to speak, closes, or runs out (then stays open).
    private func advance() {
        while !closed, let step = steps.first {
            switch step {
            case .server(let message):
                steps.removeFirst()
                continuation.yield(.message(message))
            case .expectClient, .respond:
                return
            case .close(let code, let reason):
                steps.removeFirst()
                closed = true
                continuation.yield(.closed(code: code, reason: reason))
                continuation.finish()
            }
        }
    }

    func send(_ message: WireMessage) throws {
        guard !closed else { throw MacBackendError.unreachable(.connectionLost) }
        var replies: [WireMessage] = []
        switch steps.first {
        case .expectClient(let label, let matches)?:
            guard matches(message) else { return fail(ScriptError.unexpectedClientMessage(label)) }
        case .respond(let label, let answer)?:
            guard let answer = answer(message) else { return fail(ScriptError.unexpectedClientMessage(label)) }
            replies = answer
        default:
            return fail(ScriptError.unexpectedClientMessage("unscripted"))
        }
        steps.removeFirst()
        for reply in replies { continuation.yield(.message(reply)) }
        advance()
    }

    func close() {
        // Counted before the guard: a cancelled reader may already have marked the stream closed.
        _ = closes?.next()
        guard !closed else { return }
        closed = true
        continuation.yield(.closed(code: 1000, reason: ""))
        continuation.finish()
    }

    private func fail(_ error: ScriptError) {
        closed = true
        continuation.finish(throwing: error)
    }

    private func terminated() {
        closed = true
    }
}
