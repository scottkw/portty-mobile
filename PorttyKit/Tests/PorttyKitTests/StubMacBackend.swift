import Foundation
import Synchronization
@testable import PorttyKit

/// Wire frames as the Mac sends them (protocol.go): type byte, then payload.
enum Frames {
    static func output(_ text: String) -> Data { Data([0x01]) + Data(text.utf8) }
    static func grid(_ cols: UInt16, _ rows: UInt16) -> Data {
        Data([0x02, UInt8(cols >> 8), UInt8(cols & 0xFF), UInt8(rows >> 8), UInt8(rows & 0xFF)])
    }
    static func meta(_ json: String) -> Data { Data([0x20]) + Data(json.utf8) }
    static let pong = Data([0x04])
    static let fullReplay = meta(#"{"replay":"full"}"#)
    static func offset(_ value: Int) -> Data { meta(#"{"offset":\#(value)}"#) }
    /// A join: host grid, full replay of one chunk, then the ring end at offset 7.
    static let opening = [grid(80, 24), fullReplay, output("hi"), offset(7)]
}

/// One scripted connect: what mint, info, plugin-config and the dial answer.
struct StubAttempt: Sendable {
    enum Mint: Sendable {
        /// nil gets `cap-N`, so every connect has a different token.
        case token(String?)
        case empty
        case fail(MacBackendError)
    }

    enum Open: Sendable {
        case connection(frames: [Data], closeCode: Int?, closeReason: String)
        case fail(MacBackendError)
        /// The dial hangs until the test calls `releaseGate()`, then answers with `Frames.opening`.
        case gate
    }

    static let writable = SessionInfo(id: "s1", name: "work", status: "running", hostname: "mac", perms: "read,write")

    var mint: Mint = .token(nil)
    var info: Result<SessionInfo, MacBackendError> = .success(writable)
    var font: Result<TerminalFont?, MacBackendError> = .success(nil)
    var open: Open = .connection(frames: Frames.opening, closeCode: nil, closeReason: "")

    static func failing(_ error: MacBackendError) -> StubAttempt { StubAttempt(mint: .fail(error)) }

    static func connecting(
        frames: [Data] = Frames.opening, closeCode: Int? = nil, closeReason: String = ""
    ) -> StubAttempt {
        StubAttempt(open: .connection(frames: frames, closeCode: closeCode, closeReason: closeReason))
    }
}

/// How many stub connections are open at once, and the most there ever were.
final class ConnectionGauge: Sendable {
    private let counts = Mutex((current: 0, most: 0))

    func opened() { counts.withLock { $0.current += 1; $0.most = max($0.most, $0.current) } }
    func closed() { counts.withLock { $0.current -= 1 } }
    var most: Int { counts.withLock { $0.most } }
    var current: Int { counts.withLock { $0.current } }
}

final class StubConnection: WireConnection, Sendable {
    let events: AsyncThrowingStream<WireEvent, Error>
    private let continuation: AsyncThrowingStream<WireEvent, Error>.Continuation
    private let state = Mutex((sent: [Data](), closed: false, sendsFail: false))
    private let onClosed: @Sendable () -> Void

    init(frames: [Data], closeCode: Int?, closeReason: String, onClosed: @escaping @Sendable () -> Void) {
        let (stream, continuation) = AsyncThrowingStream<WireEvent, Error>.makeStream()
        self.events = stream
        self.continuation = continuation
        self.onClosed = onClosed
        for frame in frames { continuation.yield(.message(.binary(frame))) }
        if let closeCode { closeFromMac(code: closeCode, reason: closeReason) }
    }

    var sent: [Data] { state.withLock { $0.sent } }
    var isClosed: Bool { state.withLock { $0.closed } }

    func push(_ frame: Data) { continuation.yield(.message(.binary(frame))) }

    /// Every later send throws while the receive side stays up.
    func failSends() { state.withLock { $0.sendsFail = true } }

    func closeFromMac(code: Int, reason: String) {
        guard markClosed() else { return }
        continuation.yield(.closed(code: code, reason: reason))
        continuation.finish()
    }

    func fail(_ error: Error) {
        guard markClosed() else { return }
        continuation.finish(throwing: error)
    }

    func send(_ message: WireMessage) async throws {
        try state.withLock { state in
            if state.closed || state.sendsFail { throw MacBackendError.unreachable(.connectionLost) }
            if case .binary(let data) = message { state.sent.append(data) }
        }
    }

    func close() async { closeFromMac(code: 1000, reason: "") }

    private func markClosed() -> Bool {
        let wasOpen = state.withLock { state -> Bool in
            defer { state.closed = true }
            return !state.closed
        }
        if wasOpen { onClosed() }
        return wasOpen
    }
}

/// A MacBackend for RelayConnection tests: a queue of per-connect behaviours, a record of every call with the
/// capability token it received, and a gauge of concurrent connections. Attempts past the queue use `fallback`.
actor StubMacBackend: MacBackend {
    struct Call: Equatable, CustomStringConvertible {
        enum Kind: String { case mint, info, font, open }
        let kind: Kind
        let token: String?
        let resume: UInt64?

        var description: String { [kind.rawValue, token].compactMap { $0 }.joined(separator: " ") }
    }

    let gauge = ConnectionGauge()
    private let attempts: [StubAttempt]
    private let fallback: StubAttempt
    private var mints = 0
    private var attempt = StubAttempt()
    private var token = ""
    private var calls: [Call] = []
    private var connections: [StubConnection] = []
    private var gated: [CheckedContinuation<Void, Never>] = []

    init(_ attempts: [StubAttempt] = [], fallback: StubAttempt = .failing(.unreachable(.timeout))) {
        self.attempts = attempts
        self.fallback = fallback
    }

    var mintCount: Int { mints }
    var openCount: Int { calls.filter { $0.kind == .open }.count }
    var summary: [String] { calls.map(\.description) }
    var resumes: [UInt64?] { calls.filter { $0.kind == .open }.map(\.resume) }
    func connection(_ index: Int) -> StubConnection { connections[index] }
    var connectionCount: Int { connections.count }

    func releaseGate() {
        for waiter in gated { waiter.resume() }
        gated = []
    }

    func probe() async throws -> MacProbe { throw MacBackendError.unsupported("probe") }
    func mintDesktopCap() async throws -> Capability { throw MacBackendError.unsupported("mintDesktopCap") }
    func openDesktopSignal(cap: Capability) async throws -> any WireConnection {
        throw MacBackendError.unsupported("openDesktopSignal")
    }

    func mintSessionCap(sessionID: String) async throws -> Capability {
        let index = mints
        mints += 1
        attempt = index < attempts.count ? attempts[index] : fallback
        switch attempt.mint {
        case .fail(let error):
            calls.append(Call(kind: .mint, token: nil, resume: nil))
            throw error
        case .empty:
            token = ""
        case .token(let value):
            token = value ?? "cap-\(index + 1)"
        }
        calls.append(Call(kind: .mint, token: nil, resume: nil))
        return Capability(token: token)
    }

    func sessionInfo(sessionID: String, cap: Capability) async throws -> SessionInfo {
        calls.append(Call(kind: .info, token: cap.token, resume: nil))
        return try attempt.info.get()
    }

    func pluginConfig(cap: Capability) async throws -> TerminalFont? {
        calls.append(Call(kind: .font, token: cap.token, resume: nil))
        return try attempt.font.get()
    }

    func openTerminal(sessionID: String, cap: Capability, resume: UInt64?) async throws -> any WireConnection {
        calls.append(Call(kind: .open, token: cap.token, resume: resume))
        let gauge = gauge
        let connection: StubConnection
        switch attempt.open {
        case .fail(let error):
            throw error
        case .gate:
            await withCheckedContinuation { gated.append($0) }
            gauge.opened()
            connection = StubConnection(frames: Frames.opening, closeCode: nil, closeReason: "", onClosed: { gauge.closed() })
        case .connection(let frames, let code, let reason):
            gauge.opened()
            connection = StubConnection(frames: frames, closeCode: code, closeReason: reason, onClosed: { gauge.closed() })
        }
        connections.append(connection)
        return connection
    }
}
