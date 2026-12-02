import Foundation
import OSLog

public enum RelayState: Sendable, Equatable {
    case connecting
    case open
    /// `attempt` is the 0-based index the next redial's backoff uses; a wake or a healthy connection resets it.
    case reconnecting(attempt: Int)
    case final(FinalState)
    case stopped
}

public enum WakeSignal: Sendable {
    /// The app came back to the foreground.
    case foreground
    /// The network path changed.
    case network
}

public enum PasteOutcome: Sendable, Equatable {
    /// The Mac answered the ping sent after the paste, so it read every paste frame.
    case delivered
    /// The socket closed before that answer: part of the paste may be missing. Never resent.
    case mayBeIncomplete
    /// Not open, or the session is read-only.
    case notSent
}

public enum RelayEvent: Sendable, Equatable {
    case state(RelayState)
    case output(Data)
    case grid(cols: UInt16, rows: UInt16)
    case title(String)
    /// A full replay is about to arrive over content already shown: clear the emulator first.
    case resetEmulator
    case sessionInfo(SessionInfo)
    case terminalFont(TerminalFont?)
    case bannerVisible(Bool)
    case stillTrying(Bool)
    /// Two connects in a row got no host frame; reconnecting continues.
    case stuck
}

/// One terminal session's connection to a Mac, ported from the Mac web client (relayClient.ts): reconnect with
/// backoff, resume without missing or repeated output, liveness probes, wake handling, final states and paste
/// acknowledgement. Every wait goes through the injected clock.
///
/// Each connect mints a fresh capability as a local of `runAttempt`; none is stored, so none outlives its connect
/// (CONN-04). Input and claims are dropped, never queued, unless the session is open and writable (T-05-14).
/// The session is a pure follower: the only resize that can move the grid is a user's claim. After a claim, a host
/// grid taken by someone else is echoed back as a plain report, so this socket's keystrokes never take it back (F5).
public actor RelayConnection {
    public nonisolated let events: AsyncStream<RelayEvent>

    private let continuation: AsyncStream<RelayEvent>.Continuation
    private let backend: any MacBackend
    private let sessionID: String
    private let clock: any Clock<Duration>
    private let uptime: @Sendable () -> Duration
    private let random: @Sendable () -> Double

    private enum AttemptEnd {
        case final(FinalState)
        case retry
        /// A dead socket was abandoned: dial again without a backoff wait.
        case redialNow
        case stopped
    }

    private enum Interrupt {
        case abandoned
        case connectTimeout
    }

    private struct Socket {
        let id: Int
        let outbound: AsyncStream<Data>.Continuation
        let readOnly: Bool
        /// When the first host frame arrived; nil until then.
        var openedAt: Duration?
        var lastFrameAt: Duration
        var probeSentAt: Duration?
        /// The size this socket last claimed or reported; nil until its first claim. The Mac stores it per
        /// connection and moves the grid to it on the next keystroke (INPT-06 typing claim, hub.go NoteTyping).
        var sizeOnMac: GridSize?
    }

    // Lifetime
    private var state = RelayState.stopped
    private var supervisor: Task<Void, Never>?
    private var attemptTask: Task<AttemptEnd, Never>?
    private var watchdog: Task<Void, Never>?
    private(set) var stopping = false
    /// A start() that arrived while stop() was unwinding; honoured once the stop finishes (WR-01).
    private var startAfterStop = false
    private var interrupt: Interrupt?

    // Reconnect bookkeeping
    private var attempt = 0
    private var resetAttemptOnRedial = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var waitID = 0
    private var lastWakeAt: Duration?
    private var lastTickAt = Duration.zero
    private var connectTimeouts = 0
    /// Refused dials in a row; a single one retries (CR-01).
    private var refusedDials = 0
    private var stuck = false
    private var bannerTask: Task<Void, Never>?
    private var bannerShown = false
    private var stillTryingShown = false

    // Stream position and the live socket; the tracker, rendered flag and font survive stop and start
    private var tracker = ResumeTracker()
    private var rendered = false
    private var fontLoaded = false
    private var pongSeen = false
    private var socket: Socket?
    private var socketCounter = 0
    private var pasteAcks = PasteTracker()
    private var nextPasteID = 0
    private var pasteWaiters: [Int: CheckedContinuation<PasteOutcome, Never>] = [:]

    private static let epoch = ContinuousClock.now
    private static let log = Logger(subsystem: "app.portty.mobile", category: "relay")

    public init(
        backend: any MacBackend,
        sessionID: String,
        clock: any Clock<Duration> = ContinuousClock(),
        uptime: (@Sendable () -> Duration)? = nil,
        random: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) }
    ) {
        let (stream, continuation) = AsyncStream<RelayEvent>.makeStream()
        self.events = stream
        self.continuation = continuation
        self.backend = backend
        self.sessionID = sessionID
        self.clock = clock
        // The continuous clock keeps counting through device sleep, which is what the tick-gap wake detector needs.
        self.uptime = uptime ?? { RelayConnection.epoch.duration(to: .now) }
        self.random = random
    }

    deinit { continuation.finish() }

    // MARK: Control

    /// Starts connecting. A second call while running does nothing, so there is never a second connection.
    /// A call while stop() is still unwinding runs once that stop finishes.
    public func start() {
        if stopping {
            startAfterStop = true
            return
        }
        guard supervisor == nil else { return }
        attempt = 0
        resetAttemptOnRedial = false
        connectTimeouts = 0
        refusedDials = 0
        stuck = false
        supervisor = Task { await supervise() }
    }

    /// Closes the socket and stops for good until `start()` is called again.
    public func stop() async {
        startAfterStop = false
        guard let task = supervisor else { return }
        stopping = true
        supervisor = nil
        task.cancel()
        attemptTask?.cancel()
        cutWait()
        await task.value
        stopping = false
        if startAfterStop {
            startAfterStop = false
            start()
        }
    }

    public func send(input: Data) -> Bool {
        guard state == .open, let socket, !socket.readOnly else { return false }
        for frame in ClientFrame.input(input) { socket.outbound.yield(frame) }
        return true
    }

    /// The user's size change takes the Mac's grid. Dropped unless open and writable: the Mac ignores a
    /// read-only viewer's resize.
    public func claim(cols: UInt16, rows: UInt16) -> Bool {
        guard state == .open, let socket, !socket.readOnly else { return false }
        socket.outbound.yield(ClientFrame.claimResize(cols: cols, rows: rows))
        self.socket?.sizeOnMac = GridSize(cols: Int(cols), rows: Int(rows))
        return true
    }

    /// Sends `bytes` as input frames, then a ping: the Mac's pong proves it read every frame (DEBT-05). Even a
    /// one-frame paste is acknowledged. No pong within `ping + probeGrace` reads as `.mayBeIncomplete`. Never
    /// resent, whatever the outcome.
    public func paste(_ bytes: Data) async -> PasteOutcome {
        guard state == .open, let socket, !socket.readOnly else { return .notSent }
        guard !bytes.isEmpty else { return .delivered }
        for frame in ClientFrame.input(bytes) { socket.outbound.yield(frame) }
        nextPasteID += 1
        let id = nextPasteID
        pasteAcks.awaitAck(pasteID: id, pingIndex: sendPing())
        // Bounded so a host that never pongs, or a half-open socket, cannot hold later keys behind it (WR-07);
        // the liveness check still decides about the socket.
        let timer = Task {
            do { try await clock.sleep(for: ReconnectPolicy.ping + ReconnectPolicy.probeGrace) } catch { return }
            pasteWaiters.removeValue(forKey: id)?.resume(returning: .mayBeIncomplete)
        }
        let outcome = await withCheckedContinuation { pasteWaiters[id] = $0 }
        timer.cancel()
        return outcome
    }

    public func wake(_ signal: WakeSignal) {
        guard supervisor != nil else { return }
        switch signal {
        case .foreground:
            if waiter != nil { cutWait() } else if state == .open { sendProbe() }
        case .network:
            systemWake()
        }
    }

    // MARK: Supervisor

    private func supervise() async {
        lastTickAt = uptime()
        watchdog = Task { await watchLoop() }
        setState(.connecting)
        var first = true
        var finalState: FinalState?
        loop: while !stopping {
            if !first {
                attempt += 1
                if resetAttemptOnRedial {
                    attempt = 0
                    resetAttemptOnRedial = false
                }
            }
            first = false
            let task = Task { await runAttempt() }
            attemptTask = task
            let end = await task.value
            attemptTask = nil
            if stopping { break }
            switch end {
            case .stopped:
                break loop
            case .final(let reason):
                finalState = reason
                break loop
            case .redialNow:
                enterReconnecting()
            case .retry:
                enterReconnecting()
                await wait(ReconnectPolicy.backoff(attempt: attempt, random: random()))
            }
        }
        watchdog?.cancel()
        watchdog = nil
        clearBanner()
        setState(finalState.map(RelayState.final) ?? .stopped)
        if !stopping { supervisor = nil }
    }

    /// One connect: mint, read the session, dial, then serve the socket until it ends.
    private func runAttempt() async -> AttemptEnd {
        interrupt = nil
        let wire: any WireConnection
        let readOnly: Bool
        do {
            // The capability lives only in this scope: every request of this connect uses it, none outlives it.
            let cap = try await backend.mintSessionCap(sessionID: sessionID)
            guard !cap.token.isEmpty else { throw MacBackendError.malformedResponse("empty capability") }
            let info = try await backend.sessionInfo(sessionID: sessionID, cap: cap)
            emit(.sessionInfo(info))
            if !fontLoaded {
                // The font is cosmetic: a failure uses the default and never blocks or ends the session.
                let font: TerminalFont?
                do {
                    font = try await backend.pluginConfig(cap: cap)
                } catch {
                    Self.log.error("plugin config failed; using the default terminal font")
                    font = nil
                }
                fontLoaded = true
                emit(.terminalFont(font))
            }
            readOnly = info.isReadOnly
            wire = try await backend.openTerminal(
                sessionID: sessionID, cap: cap, resume: tracker.isValid ? tracker.offset : nil
            )
        } catch {
            if stopping { return .stopped }
            // One refused dial can be a stale keep-alive or a TLS close mid-redial (-1200/-9816 is unmeasured
            // against a Mac): only two in a row read as Sharing was turned off (CR-01).
            if case MacBackendError.unreachable(.refused) = error {
                refusedDials += 1
                if refusedDials < 2 { return .retry }
            } else {
                refusedDials = 0
            }
            return end(of: ReconnectPolicy.connectFailure(error))
        }
        refusedDials = 0
        if stopping {
            await wire.close()
            return .stopped
        }
        return await serve(wire, readOnly: readOnly)
    }

    private func serve(_ wire: any WireConnection, readOnly: Bool) async -> AttemptEnd {
        socketCounter += 1
        let id = socketCounter
        let (frames, outbound) = AsyncStream<Data>.makeStream()
        socket = Socket(id: id, outbound: outbound, readOnly: readOnly, lastFrameAt: uptime())
        // One sender keeps frames in order.
        let sender = Task {
            for await frame in frames {
                do { try await wire.send(.binary(frame)) } catch {
                    // A failed send is a dead socket even if receive is still up: abandon it and redial (WR-06).
                    if socket?.id == id {
                        interrupt = .abandoned
                        attemptTask?.cancel()
                    }
                    return
                }
            }
        }
        let pinger = Task { await pingLoop(id) }
        let connectTimer = Task { await watchConnect(id) }

        var end = AttemptEnd.retry
        do {
            loop: for try await event in wire.events {
                switch event {
                case .closed(let code, let reason):
                    end = self.end(of: ReconnectPolicy.closeVerdict(code: code, reason: reason))
                    break loop
                case .message(.binary(let data)):
                    receive(data)
                case .message(.text):
                    break
                }
            }
        } catch {
            // A stream that dies after the upgrade is never a verdict on the share: both wires surface a refused
            // upgrade from openTerminal, so only a close frame or a dial error can end the session (CR-01).
            end = .retry
        }

        if stopping {
            end = .stopped
        } else if case .final = end {
            // A final close wins over a timer that fired in the same instant.
        } else if let interrupt {
            end = interrupt == .abandoned ? .redialNow : .retry
        }

        let ended = socket
        socket = nil
        if let openedAt = ended?.openedAt, uptime() - openedAt >= ReconnectPolicy.healthyReset { attempt = 0 }
        connectTimer.cancel()
        pinger.cancel()
        outbound.finish()
        sender.cancel()
        for pasteID in pasteAcks.socketClosed() {
            pasteWaiters.removeValue(forKey: pasteID)?.resume(returning: .mayBeIncomplete)
        }
        await wire.close()
        return end
    }

    private func end(of verdict: ReconnectPolicy.Verdict) -> AttemptEnd {
        switch verdict {
        case .final(let reason): .final(reason)
        case .retry: .retry
        }
    }

    // MARK: Frames

    private func receive(_ data: Data) {
        guard var current = socket else { return }
        let now = uptime()
        current.lastFrameAt = now
        current.probeSentAt = nil
        if current.openedAt == nil {
            current.openedAt = now
            connectTimeouts = 0
            stuck = false
        }
        socket = current

        let frame: ServerFrame
        do {
            frame = try ServerFrame.decode(data)
        } catch {
            // The offset can no longer be trusted: the next dial asks for a full replay.
            tracker.invalidate()
            return
        }
        switch tracker.apply(frame, hasRendered: rendered) {
        case .resetEmulator:
            emit(.resetEmulator)
            rendered = false
        case .replayComplete:
            // shortcut: open only on the offset meta, as Portty v2.0.x sends it; the web client also opens an older
            // host on its first output with no meta, which no shipped Mac needs.
            clearBanner()
            setState(.open)
        case .none:
            break
        }
        switch frame {
        case .output(let payload):
            emit(.output(payload))
            rendered = true
        case .grid(let cols, let rows):
            emit(.grid(cols: cols, rows: rows))
            followHostGrid(cols: cols, rows: rows)
        case .title(let text):
            emit(.title(text))
        case .pong:
            pongSeen = true
            for pasteID in pasteAcks.pong() { pasteWaiters.removeValue(forKey: pasteID)?.resume(returning: .delivered) }
        case .meta, .preview, .unknown:
            break
        }
    }

    /// Once this socket has claimed, the Mac applies its stored size whenever the user types. Report the host grid
    /// back (a report never moves a known grid) so typing after someone else's claim leaves that grid alone (F5).
    private func followHostGrid(cols: UInt16, rows: UInt16) {
        let grid = GridSize(cols: Int(cols), rows: Int(rows))
        guard let current = socket, let size = current.sizeOnMac, size != grid else { return }
        current.outbound.yield(ClientFrame.reportResize(cols: cols, rows: rows))
        socket?.sizeOnMac = grid
    }

    // MARK: Timers

    private func pingLoop(_ id: Int) async {
        while true {
            do { try await clock.sleep(for: ReconnectPolicy.ping) } catch { return }
            guard socket?.id == id else { return }
            sendPing()
        }
    }

    private func watchConnect(_ id: Int) async {
        do { try await clock.sleep(for: ReconnectPolicy.connect) } catch { return }
        guard let current = socket, current.id == id, current.openedAt == nil else { return }
        connectTimeouts += 1
        if connectTimeouts >= 2, !stuck {
            stuck = true
            emit(.stuck)
        }
        interrupt = .connectTimeout
        attemptTask?.cancel()
    }

    private func watchLoop() async {
        while true {
            do { try await clock.sleep(for: ReconnectPolicy.tick) } catch { return }
            tick()
        }
    }

    /// Half-open detection (relayClient.ts checkLiveness): armed by the first pong, so a host that never answers
    /// pings is never declared dead. Silence earns a probe; only an unanswered probe abandons the socket.
    private func tick() {
        let now = uptime()
        let gap = now - lastTickAt
        lastTickAt = now
        if gap > ReconnectPolicy.wakeGap { systemWake() }
        guard let current = socket, current.openedAt != nil, pongSeen else { return }
        if let probeSentAt = current.probeSentAt {
            if now - probeSentAt >= ReconnectPolicy.probeGrace {
                interrupt = .abandoned
                attemptTask?.cancel()
            }
        } else if now - current.lastFrameAt > ReconnectPolicy.dead {
            sendProbe()
        }
    }

    /// A network change or a wake from sleep: acts at most once per `wakeMinGap`, resets the backoff and skips
    /// the wait in progress, or probes an open socket. It never dials by itself, so it cannot open a second socket.
    private func systemWake() {
        let now = uptime()
        if let lastWakeAt, now - lastWakeAt < ReconnectPolicy.wakeMinGap { return }
        lastWakeAt = now
        if waiter != nil {
            cutWait()
            resetAttemptOnRedial = true
        } else if state == .open {
            attempt = 0
            sendProbe()
        } else if case .reconnecting = state {
            attempt = 0
        }
    }

    private func wait(_ delay: Duration) async {
        guard !stopping else { return }
        waitID += 1
        let id = waitID
        let timer = Task {
            do { try await clock.sleep(for: delay) } catch { return }
            if waitID == id { cutWait() }
        }
        await withCheckedContinuation { waiter = $0 }
        timer.cancel()
    }

    private func cutWait() {
        waiter?.resume()
        waiter = nil
    }

    // MARK: State

    private func enterReconnecting() {
        setState(.reconnecting(attempt: attempt))
        guard bannerTask == nil else { return }
        bannerTask = Task {
            do { try await clock.sleep(for: ReconnectPolicy.bannerDelay) } catch { return }
            guard !Task.isCancelled else { return }
            bannerShown = true
            emit(.bannerVisible(true))
            do { try await clock.sleep(for: ReconnectPolicy.stillTrying - ReconnectPolicy.bannerDelay) } catch { return }
            guard !Task.isCancelled else { return }
            stillTryingShown = true
            emit(.stillTrying(true))
        }
    }

    private func clearBanner() {
        bannerTask?.cancel()
        bannerTask = nil
        if bannerShown {
            bannerShown = false
            emit(.bannerVisible(false))
        }
        if stillTryingShown {
            stillTryingShown = false
            emit(.stillTrying(false))
        }
    }

    private func setState(_ new: RelayState) {
        guard state != new else { return }
        state = new
        emit(.state(new))
    }

    private func emit(_ event: RelayEvent) { continuation.yield(event) }

    /// Counts the ping and queues it; the returned index pairs it with its pong.
    @discardableResult
    private func sendPing() -> Int {
        socket?.outbound.yield(ClientFrame.ping)
        return pasteAcks.pingSent()
    }

    private func sendProbe() {
        guard socket != nil else { return }
        sendPing()
        socket?.probeSentAt = uptime()
    }
}
