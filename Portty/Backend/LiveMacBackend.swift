import Foundation
import Network
import os
import PorttyKit

/// Which WebSocket stack carries a terminal or signalling connection. Two cases, no protocol or factory:
/// S3 and S3c each need to run a named transport, and `WireConnection` is all callers ever see.
enum WebSocketTransport: Sendable {
    case urlSession
    case network
}

/// The only file that talks to the network (scripts/check-backend-boundary.sh enforces that rule).
/// A URL that carries a capability is never logged or interpolated into any string here.
struct LiveMacBackend: MacBackend {
    private static let log = Logger(subsystem: "app.portty.mobile", category: "backend")
    /// One frame is far below this; a hostile Mac cannot make the client buffer more (T-01-16).
    private static let maximumMessageSize = 1 << 20
    private static let handshakeTimeout: Duration = .seconds(15)
    /// An asleep Mac must show its state within about 5 s, not hold the host list for the session's 15 s (the Mac's own client probes with 5 s).
    private static let probeTimeout: TimeInterval = 5
    /// Real Mac replies are a few KB; a hostile Mac cannot make the client decode more (T-02-04).
    private static let maximumBodySize = 1 << 20

    let host: MacHost
    let transport: WebSocketTransport
    #if DIAGNOSTICS
    /// Only S3b clears this: the control that proves the Mac refuses a WebSocket without Origin.
    var sendsOrigin = true
    #else
    let sendsOrigin = true
    #endif
    private let session: URLSession

    init(host: MacHost, transport: WebSocketTransport = .urlSession) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        self.host = host
        self.transport = transport
        self.session = URLSession(configuration: config)
    }

    func probe() async throws -> MacProbe {
        Self.log.info("probe \(host.fqdn, privacy: .private)")
        let reply = try await fetch(probeRequest())
        return try MacProbe.decode(status: reply.status, headers: reply.headers, body: reply.body)
    }

    private func probeRequest() -> URLRequest {
        var request = URLRequest(url: host.httpsURL(path: "/api/sessions/meta"))
        request.timeoutInterval = Self.probeTimeout
        return request
    }

    #if DIAGNOSTICS
    /// The same 5-second probe, returning the HTTP status or the raw failure shape (plan 02-06 records device shapes with it).
    func probeShape() async -> (status: Int?, shape: NetworkErrorShape?) {
        do {
            let (_, response) = try await session.data(for: probeRequest())
            return ((response as? HTTPURLResponse)?.statusCode, nil)
        } catch {
            return (nil, Self.shape(of: error))
        }
    }
    #endif

    func mintSessionCap(sessionID: String) async throws -> Capability {
        try Self.requireSessionID(sessionID)
        return try await mint(path: "/api/peer/sessions/\(sessionID)/cap", context: .sessionCap)
    }

    func mintDesktopCap() async throws -> Capability {
        try await mint(path: "/api/peer/desktop/cap", context: .desktopCap)
    }

    func sessionInfo(sessionID: String, cap: Capability) async throws -> SessionInfo {
        try Self.requireSessionID(sessionID)
        let url = host.httpsURL(path: "/api/sessions/\(sessionID)/info", query: [URLQueryItem(name: "cap", value: cap.token)])
        let reply = try await fetch(URLRequest(url: url))
        return try SessionInfo.decode(status: reply.status, headers: reply.headers, body: reply.body)
    }

    func pluginConfig(cap: Capability) async throws -> TerminalFont? {
        let url = host.httpsURL(path: "/api/plugin-config", query: [URLQueryItem(name: "cap", value: cap.token)])
        let reply = try await fetch(URLRequest(url: url))
        return try TerminalFont.decodePluginConfig(status: reply.status, headers: reply.headers, body: reply.body)
    }

    func openTerminal(sessionID: String, cap: Capability, resume: UInt64?) async throws -> any WireConnection {
        try Self.requireSessionID(sessionID)
        var query = [URLQueryItem(name: "cap", value: cap.token)]
        if let resume { query.append(URLQueryItem(name: "resume", value: String(resume))) }
        query.append(URLQueryItem(name: "client", value: "portty-ios"))
        return try await openWire(webSocketRequest(host.webSocketURL(path: "/sessions/\(sessionID)/ws", query: query), origin: host.origin))
    }

    func openDesktopSignal(cap: Capability) async throws -> any WireConnection {
        try await openWire(desktopSignalRequest(cap: cap))
    }

    func desktopSignalRequest(cap: Capability) -> URLRequest {
        webSocketRequest(host.webSocketURL(path: "/desktop/ws", query: [URLQueryItem(name: "cap", value: cap.token)]), origin: host.origin)
    }

    // MARK: Guest (someone else's Share Desktop link)

    /// The link's own host and port, never this backend's MacHost: the guest Mac is not in the directory.
    func openGuestSignal(link: GuestLink) async throws -> any WireConnection {
        try await openWire(guestSignalRequest(for: link))
    }

    func guestSignalRequest(for link: GuestLink) -> URLRequest {
        webSocketRequest(link.signalURL, origin: link.origin)
    }

    func guestCheck(link: GuestLink) async throws -> GuestCheckResult {
        var request = URLRequest(url: link.checkURL)
        request.timeoutInterval = Self.probeTimeout
        return Self.guestCheckResult(status: try await fetch(request).status)
    }

    /// desktop_guest_routes.go GET /desktop/guest/check and writeDesktopRefusal.
    static func guestCheckResult(status: Int) -> GuestCheckResult {
        switch status {
        case 204: .ok
        case 401, 410: .linkInvalid(status: status)
        case 403: .refused
        case 429: .full
        default: .other(status: status)
        }
    }

    // MARK: HTTP

    private struct Reply {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    private func fetch(_ request: URLRequest) async throws -> Reply {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw MacBackendError.unreachable(UnreachableKind.classify(Self.shape(of: error)))
        }
        guard let http = response as? HTTPURLResponse else {
            throw MacBackendError.malformedResponse("not an HTTP response")
        }
        // shortcut: the body is already buffered by URLSession.data, so this bounds decoding, not download; stream with bytes(for:) if memory pressure shows up.
        guard data.count <= Self.maximumBodySize else {
            throw MacBackendError.malformedResponse("response too large")
        }
        var headers: [String: String] = [:]
        for case let (name as String, value as String) in http.allHeaderFields {
            headers[name] = value
        }
        return Reply(status: http.statusCode, headers: headers, body: data)
    }

    /// whois.go handlePeerCap: anything but Content-Type application/json is a 415.
    private func mint(path: String, context: MacBackendError.Context) async throws -> Capability {
        var request = URLRequest(url: host.httpsURL(path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        let reply = try await fetch(request)
        return try Capability.decode(status: reply.status, headers: reply.headers, body: reply.body, context: context)
    }

    // MARK: WebSocket

    private func webSocketRequest(_ url: URL, origin: String) -> URLRequest {
        var request = URLRequest(url: url)
        // The Mac compares Origin byte for byte against its own BaseURL (origin_mw.go).
        if sendsOrigin { request.setValue(origin, forHTTPHeaderField: "Origin") }
        return request
    }

    private func openWire(_ request: URLRequest) async throws -> any WireConnection {
        switch transport {
        case .urlSession:
            return try await URLSessionWire.open(request, maximumMessageSize: Self.maximumMessageSize, timeout: Self.handshakeTimeout)
        case .network:
            guard let url = request.url else { throw MacBackendError.malformedResponse("no WebSocket URL") }
            return try await NetworkWire.open(
                url: url, origin: request.value(forHTTPHeaderField: "Origin"),
                maximumMessageSize: Self.maximumMessageSize, timeout: Self.handshakeTimeout)
        }
    }

    /// URLComponents would double-encode a percent escape, so only characters that need none are allowed.
    /// A Mac's session ids are hex; anything else is a hostile or broken reply (trust boundary).
    private static func requireSessionID(_ sessionID: String) throws {
        guard !sessionID.isEmpty, sessionID.utf8.allSatisfy(isUnreservedPathByte) else {
            throw MacBackendError.malformedResponse("session id has unexpected characters")
        }
    }

    /// The URL error code plus the CFStream domain and code, which tell a refused port from a TLS failure.
    static func shape(of error: Error) -> NetworkErrorShape {
        let nsError = error as NSError
        return NetworkErrorShape(
            urlErrorCode: nsError.code,
            streamErrorDomain: nsError.userInfo["_kCFStreamErrorDomainKey"] as? Int,
            streamErrorCode: nsError.userInfo["_kCFStreamErrorCodeKey"] as? Int)
    }

    private static func isUnreservedPathByte(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
            || byte == 0x2D || byte == 0x2E || byte == 0x5F || byte == 0x7E
    }
}

// MARK: - URLSessionWebSocketTask transport

/// One WebSocket over its own ephemeral URLSession. The delegate is the source of the close code and reason
/// (Pitfall 5); the stream ends once the receive loop has ended and the task has completed, so a message that
/// arrived before the close is never dropped behind it.
private final class URLSessionWire: NSObject, WireConnection, URLSessionWebSocketDelegate, @unchecked Sendable {
    let events: AsyncThrowingStream<WireEvent, Error>
    private let continuation: AsyncThrowingStream<WireEvent, Error>.Continuation

    private struct State {
        var openWaiter: CheckedContinuation<Void, Error>?
        var openOutcome: Result<Void, Error>?
        var closeInfo: (code: Int, reason: String)?
        var closedByUs = false
        var completed = false
        var completionError: Error?
        var receiveEnded = false
        var finished = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    // Set once in start(), before the task runs; read afterwards from delegate and receive callbacks.
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?

    private override init() {
        (events, continuation) = AsyncThrowingStream<WireEvent, Error>.makeStream()
        super.init()
        // The consumer cancelling or dropping the stream tears the socket down.
        continuation.onTermination = { [weak self] _ in self?.task?.cancel() }
    }

    static func open(_ request: URLRequest, maximumMessageSize: Int, timeout: Duration) async throws -> URLSessionWire {
        let wire = URLSessionWire()
        try await wire.start(request, maximumMessageSize: maximumMessageSize, timeout: timeout)
        return wire
    }

    private func start(_ request: URLRequest, maximumMessageSize: Int, timeout: Duration) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = maximumMessageSize
        self.session = session
        self.task = task

        let watchdog = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.resolveOpen(.failure(MacBackendError.unreachable(.timeout)))
            self?.task?.cancel()
        }
        defer { watchdog.cancel() }
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
                    let early: Result<Void, Error>? = state.withLock { state in
                        if let outcome = state.openOutcome { return outcome }
                        state.openWaiter = waiter
                        return nil
                    }
                    if let early { waiter.resume(with: early) }
                    task.resume()
                }
            } onCancel: {
                resolveOpen(.failure(CancellationError()))
                task.cancel()
            }
        } catch {
            // The receive loop never starts, so finishIfDone() would never invalidate: a failed open
            // would keep the session (and its strong delegate, this object) alive forever (WR-03).
            session.invalidateAndCancel()
            continuation.finish(throwing: error)
            throw error
        }
        Task { [weak self] in await self?.receiveLoop() }
    }

    private func resolveOpen(_ outcome: Result<Void, Error>) {
        let waiter: CheckedContinuation<Void, Error>? = state.withLock { state in
            guard state.openOutcome == nil else { return nil }
            state.openOutcome = outcome
            defer { state.openWaiter = nil }
            return state.openWaiter
        }
        waiter?.resume(with: outcome)
    }

    private func receiveLoop() async {
        guard let task else { return }
        while true {
            do {
                switch try await task.receive() {
                case .data(let data): continuation.yield(.message(.binary(data)))
                case .string(let text): continuation.yield(.message(.text(text)))
                @unknown default: continue
                }
            } catch {
                break
            }
        }
        state.withLock { $0.receiveEnded = true }
        finishIfDone()
    }

    private func finishIfDone() {
        let outcome: (closed: (code: Int, reason: String)?, error: Error?)? = state.withLock { state in
            // Claim `finished` in the same acquisition that reads the flags, so the receive loop and the
            // delegate completion cannot both emit a terminal event (WR-06).
            guard state.receiveEnded, state.completed, !state.finished else { return nil }
            state.finished = true
            if let info = state.closeInfo { return (info, nil) }
            if state.closedByUs { return ((1000, ""), nil) }
            if let error = state.completionError { return (nil, error) }
            return ((1005, ""), nil)
        }
        guard let outcome else { return }
        if let closed = outcome.closed {
            continuation.yield(.closed(code: closed.code, reason: closed.reason))
            continuation.finish()
        } else if let error = outcome.error {
            continuation.finish(throwing: Self.mapped(error))
        }
        session?.finishTasksAndInvalidate()
    }

    private static func mapped(_ error: Error) -> Error {
        if error is CancellationError { return MacBackendError.unreachable(.cancelled) }
        if let urlError = error as? URLError {
            return MacBackendError.unreachable(UnreachableKind.classify(LiveMacBackend.shape(of: urlError)))
        }
        return MacBackendError.unreachable(.other(0))
    }

    // MARK: URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        resolveOpen(.success(()))
    }

    func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?
    ) {
        let text = reason.map { String(decoding: $0, as: UTF8.self) } ?? ""
        state.withLock { $0.closeInfo = (closeCode.rawValue, text) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let wasOpen = state.withLock { state -> Bool in
            state.completed = true
            state.completionError = error
            if case .success? = state.openOutcome { return true }
            return false
        }
        if !wasOpen { resolveOpen(.failure(refusal(for: task, error: error))) }
        finishIfDone()
    }

    /// A refused upgrade carries the HTTP response on the task (assumption A2); no response and a
    /// bad-server-response error is still a refusal, anything else is the network failing.
    private func refusal(for task: URLSessionTask, error: Error?) -> Error {
        if let http = task.response as? HTTPURLResponse {
            let marker = http.value(forHTTPHeaderField: "X-Portty") == "1"
            return MacBackendError.handshakeRefused(status: http.statusCode, porttyMarker: marker)
        }
        if let urlError = error as? URLError {
            if urlError.code == .badServerResponse { return MacBackendError.handshakeRefused(status: nil, porttyMarker: false) }
            return MacBackendError.unreachable(UnreachableKind.classify(LiveMacBackend.shape(of: urlError)))
        }
        return MacBackendError.unreachable(.other(0))
    }

    // MARK: WireConnection

    func send(_ message: WireMessage) async throws {
        guard let task else { throw MacBackendError.unreachable(.connectionLost) }
        do {
            switch message {
            case .binary(let data): try await task.send(.data(data))
            case .text(let text): try await task.send(.string(text))
            }
        } catch {
            throw Self.mapped(error)
        }
    }

    func close() async {
        state.withLock { $0.closedByUs = true }
        task?.cancel(with: .normalClosure, reason: nil)
    }
}

// MARK: - NWProtocolWebSocket transport (S3c, the recorded fallback)

/// Same semantics as `URLSessionWire`. The Network framework does not expose a close reason or a handshake
/// status, so `.closed` carries an empty reason and a refused upgrade surfaces as `unreachable`.
private final class NetworkWire: WireConnection, @unchecked Sendable {
    let events: AsyncThrowingStream<WireEvent, Error>
    private let continuation: AsyncThrowingStream<WireEvent, Error>.Continuation
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "app.portty.mobile.nwwire")

    private struct State {
        var openWaiter: CheckedContinuation<Void, Error>?
        var openOutcome: Result<Void, Error>?
        var finished = false
        var closedByUs = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    private init(url: URL, origin: String?, maximumMessageSize: Int) {
        (events, continuation) = AsyncThrowingStream<WireEvent, Error>.makeStream()
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        options.maximumMessageSize = maximumMessageSize
        if let origin { options.setAdditionalHeaders([(name: "Origin", value: origin)]) }
        // NWParameters.tls for wss (assumption A8): the WebSocket protocol goes on top of TLS.
        let parameters = NWParameters.tls
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        connection = NWConnection(to: .url(url), using: parameters)
        continuation.onTermination = { [connection] _ in connection.cancel() }
    }

    static func open(url: URL, origin: String?, maximumMessageSize: Int, timeout: Duration) async throws -> NetworkWire {
        let wire = NetworkWire(url: url, origin: origin, maximumMessageSize: maximumMessageSize)
        let watchdog = Task { [weak wire] in
            do { try await Task.sleep(for: timeout) } catch { return }
            wire?.resolveOpen(.failure(MacBackendError.unreachable(.timeout)))
            wire?.connection.cancel()
        }
        defer { watchdog.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
                // An already-cancelled task runs onCancel first and records the outcome; resume from it
                // instead of waiting on a connection that was cancelled before start() (WR-04).
                let early: Result<Void, Error>? = wire.state.withLock { state in
                    if let outcome = state.openOutcome { return outcome }
                    state.openWaiter = waiter
                    return nil
                }
                if let early {
                    waiter.resume(with: early)
                    return
                }
                wire.connection.stateUpdateHandler = { [weak wire] newState in wire?.handle(newState) }
                wire.connection.start(queue: wire.queue)
            }
        } onCancel: {
            wire.resolveOpen(.failure(CancellationError()))
            wire.connection.cancel()
        }
        wire.receiveNext()
        return wire
    }

    private func resolveOpen(_ outcome: Result<Void, Error>) {
        let waiter: CheckedContinuation<Void, Error>? = state.withLock { state in
            guard state.openOutcome == nil else { return nil }
            state.openOutcome = outcome
            defer { state.openWaiter = nil }
            return state.openWaiter
        }
        waiter?.resume(with: outcome)
    }

    private func handle(_ newState: NWConnection.State) {
        switch newState {
        case .ready:
            resolveOpen(.success(()))
        case .failed(let error):
            fail(MacBackendError.unreachable(Self.kind(error)))
        case .cancelled:
            resolveOpen(.failure(MacBackendError.unreachable(.cancelled)))
            end(closed: state.withLock { $0.closedByUs } ? (1000, "") : nil)
        default:
            break
        }
    }

    private func fail(_ error: Error) {
        resolveOpen(.failure(error))
        let first = state.withLock { state -> Bool in
            defer { state.finished = true }
            return !state.finished
        }
        if first { continuation.finish(throwing: error) }
        connection.cancel()
    }

    private func end(closed: (code: Int, reason: String)?) {
        let first = state.withLock { state -> Bool in
            defer { state.finished = true }
            return !state.finished
        }
        guard first else { return }
        if let closed { continuation.yield(.closed(code: closed.code, reason: closed.reason)) }
        continuation.finish()
    }

    private static func kind(_ error: NWError) -> UnreachableKind {
        switch error {
        case .posix(let code):
            switch code {
            case .ECONNREFUSED: .refused
            case .ETIMEDOUT: .timeout
            default: .other(-1)
            }
        case .dns: .dns
        case .tls: .tls
        default: .other(-1)
        }
    }

    private func receiveNext() {
        connection.receiveMessage { [weak self] data, context, isComplete, error in
            guard let self else { return }
            if let error {
                self.fail(MacBackendError.unreachable(Self.kind(error)))
                return
            }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            // No frame and no data on a completed read is end of stream (peer dropped TCP without a close
            // frame); re-arming here would spin hot (WR-05).
            if metadata == nil, data == nil, isComplete {
                self.end(closed: self.state.withLock { $0.closedByUs } ? (1000, "") : (1005, ""))
                self.connection.cancel()
                return
            }
            switch metadata?.opcode {
            case .binary?:
                self.continuation.yield(.message(.binary(data ?? Data())))
            case .text?:
                self.continuation.yield(.message(.text(String(decoding: data ?? Data(), as: UTF8.self))))
            case .close?:
                let code: Int
                switch metadata?.closeCode {
                case .protocolCode(let defined)?: code = Int(defined.rawValue)
                case .applicationCode(let value)?, .privateCode(let value)?: code = Int(value)
                case nil: code = 1005
                @unknown default: code = 1005
                }
                self.end(closed: (code, ""))
                self.connection.cancel()
                return
            default:
                break
            }
            self.receiveNext()
        }
    }

    // MARK: WireConnection

    func send(_ message: WireMessage) async throws {
        let opcode: NWProtocolWebSocket.Opcode
        let payload: Data
        switch message {
        case .binary(let data): (opcode, payload) = (.binary, data)
        case .text(let text): (opcode, payload) = (.text, Data(text.utf8))
        }
        let context = NWConnection.ContentContext(
            identifier: "message", metadata: [NWProtocolWebSocket.Metadata(opcode: opcode)])
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.send(content: payload, contentContext: context, isComplete: true, completion: .contentProcessed { error in
                if let error {
                    done.resume(throwing: MacBackendError.unreachable(Self.kind(error)))
                } else {
                    done.resume()
                }
            })
        }
    }

    func close() async {
        state.withLock { $0.closedByUs = true }
        let frame = NWProtocolWebSocket.Metadata(opcode: .close)
        frame.closeCode = .protocolCode(.normalClosure)
        let context = NWConnection.ContentContext(identifier: "close", metadata: [frame])
        connection.send(content: nil, contentContext: context, isComplete: true, completion: .contentProcessed { [connection] _ in
            connection.cancel()
        })
    }
}
