#if DIAGNOSTICS
import Foundation
import Observation
import PorttyKit
import UIKit

enum RowID: String, Codable, Sendable, CaseIterable {
    case S1, S2, S3, S3b, S3c, S3d, S4, S5, S6, S7, S8, E
}

enum RowStatus: String, Codable, Sendable {
    case pending, running, pass, fail, skip, interrupted
}

struct DiagnosticsRow: Identifiable {
    let id: RowID
    let title: String
    var status: RowStatus = .pending
    var ms: Int?
    var detail = ""
    var human: String?
}

/// The failure situations plan 02-06 measures on a device (RESEARCH Pitfall 3).
enum ErrorScenario: String, Codable, CaseIterable, Sendable {
    case nothingShared, notPorttyDevice, offlineDevice, unknownName, tailscaleOff
}

/// One row E measurement. `kind` is the classified UnreachableKind, or "http <status>" when the host answered.
/// It never holds the target host.
struct ErrorShapeRecord: Codable, Sendable {
    let scenario: ErrorScenario
    let status: Int?
    let shape: NetworkErrorShape?
    let kind: String
    let tailscaleInterfaceUp: Bool
    let ms: Int
}

/// A row's failure, with the one-line detail the Diagnostics screen and the results JSON show.
struct RowFailure: Error, Sendable {
    let detail: String
    init(_ detail: String) { self.detail = detail }
}

@MainActor @Observable
final class DiagnosticsModel {
    static let hostKey = "diagnostics.host"
    static let sessionKey = "diagnostics.session"
    static let defaultSession = "portty-mobile-spike"
    /// The host value that selects the built-in fake Mac instead of the network.
    static let scriptedHost = "scripted"

    /// Never compiled in: empty until the user types one or passes it with -diagnostics-autorun.
    var host: String
    /// The throwaway session every connecting row opens. Diagnostics never opens any other session (T-01-13).
    var sessionName: String
    var rows: [DiagnosticsRow] = [
        DiagnosticsRow(id: .S1, title: "GET /api/sessions/meta"),
        DiagnosticsRow(id: .S2, title: "Mint a session capability"),
        DiagnosticsRow(id: .S3, title: "Terminal WebSocket with Origin"),
        DiagnosticsRow(id: .S3b, title: "Same WebSocket without Origin (control)"),
        DiagnosticsRow(id: .S3c, title: "Terminal over the Network framework (fallback)"),
        DiagnosticsRow(id: .S3d, title: "Mac web terminal in a web view (fallback, manual)"),
        DiagnosticsRow(id: .S4, title: "SwiftTerm live view (manual)"),
        DiagnosticsRow(id: .S5, title: "Local Network prompt (manual)"),
        DiagnosticsRow(id: .S6, title: "Desktop capability and video (video manual)"),
        DiagnosticsRow(id: .S7, title: "Touch input in the desktop page (manual)"),
        DiagnosticsRow(id: .S8, title: "Native /desktop/ws hello"),
        DiagnosticsRow(id: .E, title: "Probe error shape (manual, repeatable)"),
    ].filter { !DiagnosticsModel.releaseHidden.contains($0.id) }
    #if DEBUG
    private static let releaseHidden: Set<RowID> = []
    #else
    /// S3d, S6 and S7 load a Mac page in a web view: Phase 1 spike rows, superseded by the bundled viewer (DESK-13).
    private static let releaseHidden: Set<RowID> = [.S3d, .S6, .S7]
    #endif
    /// Row E's target host; empty means the main host field. Never written to results.
    var errorTarget = ""
    var errorScenario = ErrorScenario.nothingShared
    private(set) var errorShapes: [ErrorShapeRecord] = []
    var isRunning = false

    /// How long S3 keeps the socket open: past the Mac's 30 s ping plus 15 s timeout (assumption A1).
    var holdSeconds: Int
    var joinDeadline: Duration = .seconds(10)
    /// An app-level ping must be answered within this (RESEARCH Liveness and close semantics).
    var pongDeadline: Duration = .seconds(5)
    /// manager.go helloTimeout.
    var helloDeadline: Duration = .seconds(10)

    private var script = MacScript.demo

    /// Rows with no automated part: runAll records "manual" for them until a human answers.
    private static let manualOnly: Set<RowID> = [.S3d, .S4, .S5, .S7, .E]

    init(
        host: String = UserDefaults.standard.string(forKey: DiagnosticsModel.hostKey) ?? "",
        session: String? = nil
    ) {
        self.host = host
        let scripted = host.lowercased() == Self.scriptedHost
        self.sessionName = session
            ?? (scripted ? "demo" : UserDefaults.standard.string(forKey: Self.sessionKey) ?? Self.defaultSession)
        self.holdSeconds = scripted ? 0 : 65
    }

    static func scripted() -> DiagnosticsModel {
        DiagnosticsModel(host: scriptedHost)
    }

    static func scripted(probeDelay: Duration) -> DiagnosticsModel {
        let model = scripted()
        model.script.probeDelay = probeDelay
        return model
    }

    /// A fake Mac whose terminal plays `frames` (server frames, in order) and then waits for a ping it never
    /// answers. Tests build custom scripts from raw frame bytes without importing PorttyKit.
    static func scripted(terminal frames: [Data]) -> DiagnosticsModel {
        let model = scripted()
        model.script.terminal = frames.map { .server(.binary($0)) }
            + [.expectClient("ping", { $0 == .binary(Data([0x12])) })]
        return model
    }

    /// A fake Mac whose desktop expects the client hello and then sends `texts` (signalling JSON, in order).
    static func scripted(desktop texts: [String]) -> DiagnosticsModel {
        let model = scripted()
        model.script.desktop = Array(model.script.desktop.prefix(1)) + texts.map { .server(.text($0)) }
        return model
    }

    func saveHost() {
        UserDefaults.standard.set(host, forKey: Self.hostKey)
    }

    func saveSession() {
        UserDefaults.standard.set(sessionName, forKey: Self.sessionKey)
    }

    private var isScripted: Bool { host.lowercased() == Self.scriptedHost }

    /// Rows never run concurrently: a call while a run is in progress is ignored.
    /// Manual rows have nothing to run; their sheets and controls live in DiagnosticsView.
    func run(_ id: DiagnosticsRow.ID) async {
        guard !isRunning, !Self.manualOnly.contains(id) else { return }
        isRunning = true
        defer { isRunning = false }
        await perform(id)
    }

    func runAll() async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        for row in rows {
            if Task.isCancelled { break }
            if Self.manualOnly.contains(row.id) {
                // An exported results JSON never carries a row in its initial state.
                if row.human == nil, errorShapes.isEmpty || row.id != .E { set(row.id, .skip, "manual") }
                continue
            }
            if row.id == .S3c, status(.S3) == .pass {
                set(.S3c, .skip, "not needed: S3 passed")
                continue
            }
            await perform(row.id)
        }
    }

    /// A human's answer for S4, S5, S3d, S6 (video) or S7. "No" fails the row; S5 only records.
    func setHuman(_ id: RowID, _ answer: String) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].human = answer
        switch id {
        case .S5:
            rows[index].status = .pass
            rows[index].detail = "recorded"
        case .S6:
            if answer == "No" {
                rows[index].status = .fail
                rows[index].detail = "video: no"
            }
        default:
            rows[index].status = answer == "No" ? .fail : .pass
            rows[index].detail = "manual"
        }
    }

    private func status(_ id: RowID) -> RowStatus? {
        rows.first { $0.id == id }?.status
    }

    private func set(_ id: RowID, _ status: RowStatus, _ detail: String) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].status = status
        rows[index].detail = detail
    }

    private func perform(_ id: DiagnosticsRow.ID) async {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].status = .running
        let start = ContinuousClock.now
        var (result, detail) = await execute(id)
        let elapsed = start.duration(to: .now)
        // The video answer is the pass criterion of S6; the automated mint only unlocks it.
        if id == .S6, result == .pass, rows[index].human == "No" {
            (result, detail) = (.fail, "\(detail); video: no")
        }
        // Cancelling a run interrupts the row it was on, whatever error the transport surfaced.
        rows[index].status = Task.isCancelled && result != .pass ? .interrupted : result
        rows[index].detail = detail
        rows[index].ms = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
    }

    private func execute(_ id: DiagnosticsRow.ID) async -> (RowStatus, String) {
        switch id {
        case .S1: await runS1()
        case .S2: await runS2()
        case .S3: await guarded { try await terminalStream(transport: .urlSession) }
        case .S3b: await runS3b()
        case .S3c: await runS3c()
        case .S6: await runS6()
        case .S8: await runS8()
        case .S3d, .S4, .S5, .S7, .E: (.skip, "manual")
        }
    }

    /// Runs a row body: its returned text is the pass detail, a thrown RowFailure or MacBackendError is the failure.
    private func guarded(_ body: () async throws -> String) async -> (RowStatus, String) {
        do {
            return (.pass, try await body())
        } catch let failure as RowFailure {
            return (.fail, failure.detail)
        } catch let error as MacBackendError {
            return (.fail, Self.describe(error))
        } catch is CancellationError {
            return (.interrupted, "cancelled")
        } catch {
            return (.fail, "error: \(type(of: error))")
        }
    }

    private func makeBackend(transport: WebSocketTransport = .urlSession, sendsOrigin: Bool = true) throws -> any MacBackend {
        if isScripted { return ScriptedMacBackend(script: script) }
        do {
            var backend = LiveMacBackend(host: try MacHost(host), transport: transport)
            backend.sendsOrigin = sendsOrigin
            return backend
        } catch {
            throw RowFailure("invalid host")
        }
    }

    private func targetSession(on backend: any MacBackend) async throws -> SessionMeta {
        let probe = try await backend.probe()
        guard let session = probe.sessions.first(where: { $0.name == sessionName }) else {
            throw RowFailure("target-session-not-shared")
        }
        return session
    }

    private func runS1() async -> (RowStatus, String) {
        await guarded {
            let probe = try await makeBackend().probe()
            return "sessions=\(probe.sessions.count) desktopAlways=\(probe.desktopAlways)"
        }
    }

    private func runS2() async -> (RowStatus, String) {
        await guarded {
            let backend = try makeBackend()
            let session = try await targetSession(on: backend)
            let cap = try await backend.mintSessionCap(sessionID: session.id)
            return "capLength=\(cap.length) session=\(session.name)"
        }
    }

    // MARK: Terminal stream (S3, S3b, S3c)

    private func runS3b() async -> (RowStatus, String) {
        if isScripted { return (.skip, "scripted host has no network transport") }
        return await guarded {
            let backend = try makeBackend()
            let session = try await targetSession(on: backend)
            let cap = try await backend.mintSessionCap(sessionID: session.id)
            let control = try makeBackend(sendsOrigin: false)
            do {
                let connection = try await control.openTerminal(sessionID: session.id, cap: cap, resume: nil)
                await connection.close()
                // Contradicts origin_mw.go: a RULE 0 surprise for the SUMMARY, not a pass.
                throw RowFailure("origin-not-enforced")
            } catch MacBackendError.handshakeRefused(let status, let marker) {
                return try Self.originControlDetail(status: status, marker: marker)
            }
        }
    }

    /// Only positive evidence passes (WR-07). requireAllowedOrigin is outermost and answers a missing Origin
    /// with a bare 403 "forbidden" and no X-Portty header; the marker is set only by the identity gate behind
    /// it. So 403 without the marker is the Origin refusal, 403 with it means the request got past the Origin
    /// check, and a nil status proves nothing (any handshake failure produces it).
    static func originControlDetail(status: Int?, marker: Bool) throws -> String {
        guard let status else { throw RowFailure("refused, status unavailable (assumption A2), inconclusive") }
        guard status == 403 else { throw RowFailure("refused with status \(status), expected 403") }
        guard !marker else { throw RowFailure("refused 403 by the identity gate (X-Portty), not by the Origin check") }
        return "refused status=403"
    }

    private func runS3c() async -> (RowStatus, String) {
        if isScripted { return (.skip, "scripted host has no network transport") }
        return await guarded { try await terminalStream(transport: .network) }
    }

    /// The transport the S4 live view uses: the Network framework only when S3 failed and S3c passed.
    var terminalTransport: WebSocketTransport {
        status(.S3) == .fail && status(.S3c) == .pass ? .network : .urlSession
    }

    /// Mints a fresh capability (kept in a local only) and opens the target session's terminal stream.
    /// Never sends a resize or claim frame (RESEARCH anti-pattern "claiming the grid in the spike").
    func openSpikeTerminal() async throws -> any WireConnection {
        let backend = try makeBackend(transport: terminalTransport)
        let session = try await targetSession(on: backend)
        let cap = try await backend.mintSessionCap(sessionID: session.id)
        return try await backend.openTerminal(sessionID: session.id, cap: cap, resume: nil)
    }

    private func terminalStream(transport: WebSocketTransport) async throws -> String {
        let backend = try makeBackend(transport: transport)
        let session = try await targetSession(on: backend)
        let cap = try await backend.mintSessionCap(sessionID: session.id)
        let connection = try await backend.openTerminal(sessionID: session.id, cap: cap, resume: nil)
        let observation = TerminalObservation()
        let consumer = Task {
            do {
                for try await event in connection.events { await observation.ingest(event) }
                await observation.streamEnded()
            } catch {
                await observation.fail(Self.errorDetail(error))
            }
        }
        defer { consumer.cancel() }
        do {
            let detail = try await probeStream(connection, observation)
            await connection.close()
            return detail
        } catch {
            await connection.close()
            throw error
        }
    }

    private func probeStream(_ connection: any WireConnection, _ observation: TerminalObservation) async throws -> String {
        let joined = await wait(for: joinDeadline) {
            let seen = await observation.offset != nil
            let broken = await observation.isBroken
            return seen || broken
        }
        try await observation.throwIfBroken()
        guard joined else { throw RowFailure("join timeout: no offset meta") }
        try await pingRound(connection, observation)
        // Draining only: a drop here means the Mac's own ping or timeout cut us off (assumption A1).
        if await wait(for: .seconds(holdSeconds), until: { await observation.isBroken }) {
            try await observation.throwIfBroken()
        }
        try await pingRound(connection, observation)
        return await observation.summary(held: holdSeconds)
    }

    private func pingRound(_ connection: any WireConnection, _ observation: TerminalObservation) async throws {
        let before = await observation.pongs
        try await connection.send(.binary(ClientFrame.ping))
        let answered = await wait(for: pongDeadline) {
            let pongs = await observation.pongs
            let broken = await observation.isBroken
            return pongs > before || broken
        }
        try await observation.throwIfBroken()
        guard answered else { throw RowFailure("pong timeout") }
    }

    /// Polls `condition` every 20 ms until it holds or `deadline` passes; false on timeout or cancellation.
    private func wait(for deadline: Duration, until condition: () async -> Bool) async -> Bool {
        let end = ContinuousClock.now + deadline
        while ContinuousClock.now < end {
            if await condition() { return true }
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return false }
        }
        return await condition()
    }

    // MARK: Desktop (S6, S8)

    private func runS6() async -> (RowStatus, String) {
        await guarded {
            let cap = try await makeBackend().mintDesktopCap()
            return "mint ok capLength=\(cap.length); video: manual"
        }
    }

    private func runS8() async -> (RowStatus, String) {
        await guarded {
            let backend = try makeBackend()
            let cap = try await backend.mintDesktopCap()
            let connection = try await backend.openDesktopSignal(cap: cap)
            do {
                // No offer is sent, so the Mac never starts capture.
                let detail = try await helloExchange(connection)
                await connection.close()
                return detail
            } catch {
                await connection.close()
                throw error
            }
        }
    }

    private func helloExchange(_ connection: any WireConnection) async throws -> String {
        let hello = SignalMessage.hello(Hello(v: 1, caps: ["video": 1, "input": 1]))
        try await connection.send(.text(try hello.encodedText()))
        guard let event = try await Self.nextEvent(of: connection, within: helloDeadline) else {
            throw RowFailure("hello timeout")
        }
        let text: String
        switch event {
        case .closed(let code, let reason): throw RowFailure("closed before hello code=\(code) reason=\(reason.prefix(40))")
        case .message(.binary): throw RowFailure("binary frame instead of hello")
        case .message(.text(let received)): text = received
        }
        let message: SignalMessage
        do {
            message = try SignalMessage.decode(text: text)
        } catch {
            throw RowFailure("malformed hello")
        }
        switch message {
        case .hello(let reply):
            do {
                let valid = try reply.validatedServerHello()
                let rights = (valid.rights ?? [:]).filter(\.value).keys.sorted().joined(separator: ",")
                return "viewer=\(valid.viewer ?? "") version=\(valid.version ?? "none") rights=\(rights)"
            } catch Hello.ValidationError.versionMismatch(let version) {
                throw RowFailure("version mismatch: server v=\(version)")
            } catch {
                throw RowFailure("bad viewer id in hello")
            }
        case .error(let failure):
            throw RowFailure("mac error code=\(failure.code.prefix(40))")
        default:
            throw RowFailure("first message was not hello")
        }
    }

    /// The first event within `deadline`, or nil when it passes first.
    private static func nextEvent(of connection: any WireConnection, within deadline: Duration) async throws -> WireEvent? {
        try await withThrowingTaskGroup(of: WireEvent?.self) { group in
            group.addTask {
                var iterator = connection.events.makeAsyncIterator()
                guard let event = try await iterator.next() else { throw RowFailure("stream ended") }
                return event
            }
            group.addTask {
                try await Task.sleep(for: deadline)
                return nil
            }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }
    }

    // MARK: Row E

    /// Probes the target once (the same 5 s request the host list will use) and records what came back.
    /// The scripted host answers with a canned refused shape.
    func recordErrorShape() async {
        let start = ContinuousClock.now
        let outcome: (status: Int?, shape: NetworkErrorShape?)
        if isScripted {
            outcome = (nil, NetworkErrorShape(urlErrorCode: -1004, streamErrorDomain: 1, streamErrorCode: 61))
        } else {
            let target = errorTarget.isEmpty ? host : errorTarget
            guard let macHost = try? MacHost(target) else {
                set(.E, .fail, "invalid host")
                return
            }
            outcome = await LiveMacBackend(host: macHost).probeShape()
        }
        let elapsed = start.duration(to: .now)
        let kind = outcome.shape.map { "\(UnreachableKind.classify($0))" } ?? "http \(outcome.status.map(String.init) ?? "none")"
        errorShapes.append(ErrorShapeRecord(
            scenario: errorScenario, status: outcome.status, shape: outcome.shape, kind: kind,
            tailscaleInterfaceUp: TailscaleInterface.isUp(),
            ms: Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)))
        set(.E, .pass, "\(errorShapes.count) recorded")
    }

    // MARK: Pages that carry a capability (S6 viewer, S7, S3d): Debug builds only (DESK-13)

    #if DEBUG
    /// https://FQDN:7444/desktop/?cap=CAP. The URL goes straight to DesktopWebView: never logged, never shown.
    func desktopPageURL() async throws -> URL {
        let macHost = try pageHost()
        let cap = try await makeBackend().mintDesktopCap()
        return macHost.httpsURL(path: "/desktop/", query: [URLQueryItem(name: "cap", value: cap.token)])
    }

    /// https://FQDN:7444/sessions/ID?cap=CAP for the target session (S3d).
    func webTerminalURL() async throws -> URL {
        let macHost = try pageHost()
        let backend = try makeBackend()
        let session = try await targetSession(on: backend)
        let cap = try await backend.mintSessionCap(sessionID: session.id)
        return macHost.httpsURL(path: "/sessions/\(session.id)", query: [URLQueryItem(name: "cap", value: cap.token)])
    }

    private func pageHost() throws -> MacHost {
        if isScripted { throw RowFailure("scripted host has no web pages") }
        do { return try MacHost(host) } catch { throw RowFailure("invalid host") }
    }
    #endif

    // MARK: Descriptions

    private static func describe(_ error: MacBackendError) -> String {
        switch error {
        case .unreachable(let code): "unreachable: \(code)"
        case .otherAccount: "http 403 other-account"
        case .notPortty(let status): "http \(status) not-portty"
        case .macFault: "http 503 mac-fault"
        case .notShared: "http 404 not-shared"
        case .desktopOff: "http 404 desktop-off"
        case .unsupportedMediaType: "http 415"
        case .unexpectedStatus(let status): "http \(status)"
        case .malformedResponse(let why): "malformed: \(why)"
        case .handshakeRefused(let status, let marker):
            "handshake refused status=\(status.map(String.init) ?? "unavailable") portty=\(marker)"
        case .unsupported(let name): "unsupported: \(name)"
        }
    }

    fileprivate static func errorDetail(_ error: Error) -> String {
        if let error = error as? MacBackendError { return describe(error) }
        if let error = error as? RowFailure { return error.detail }
        return "error: \(type(of: error))"
    }

    // MARK: Results

    private struct Results: Encodable {
        struct Row: Encodable {
            let id: String
            let status: String
            let ms: Int?
            let detail: String
            let human: String?
        }

        let schema = 1
        let host: String
        let device: String
        let system: String
        let build: String
        let appVersion: String
        let rows: [Row]
        let errorShapes: [ErrorShapeRecord]
    }

    func resultsJSON() -> String {
        var uts = utsname()
        uname(&uts)
        let machine = withUnsafeBytes(of: &uts.machine) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        let info = Bundle.main.infoDictionary!
        let results = Results(
            host: host,
            device: machine,
            system: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            build: info["CFBundleVersion"] as! String,
            appVersion: info["CFBundleShortVersionString"] as! String,
            rows: rows.map { Results.Row(id: $0.id.rawValue, status: $0.status.rawValue, ms: $0.ms, detail: $0.detail, human: $0.human) },
            errorShapes: errorShapes
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try! encoder.encode(results), as: UTF8.self)
    }

    // MARK: Headless mode

    /// `-diagnostics-autorun <host>`: run every automatable row, print one PORTTY-DIAG line, exit 0/1; 2 on watchdog.
    static func autorun(arguments: [String]) {
        let flag = arguments.firstIndex(of: "-diagnostics-autorun")!
        let host = arguments.indices.contains(flag + 1) ? arguments[flag + 1] : ""
        let model = DiagnosticsModel(host: host)

        Task {
            await model.runAll()
            write("PORTTY-DIAG \(model.resultsJSON())\n")
            let failed = model.rows.contains { $0.status == .fail || $0.status == .interrupted }
            exit(failed ? 1 : 0)
        }
        Task.detached {
            do { try await Task.sleep(for: .seconds(180)) } catch { return }
            write("PORTTY-DIAG-TIMEOUT\n")
            exit(2)
        }
    }

    private nonisolated static func write(_ line: String) {
        FileHandle.standardOutput.write(Data(line.utf8))
    }
}

/// What the terminal stream has shown so far. One consumer task feeds it; the row polls it.
/// Frames are decoded by PorttyKit and fed to ResumeTracker exactly as the real client will.
private actor TerminalObservation {
    private var tracker = ResumeTracker()
    private var replay: ReplayMode?
    private var chunks = 0
    private var replayBytes = 0
    private var grid: String?
    private var failure: String?
    private var closed: String?
    private(set) var offset: UInt64?
    private(set) var pongs = 0

    var isBroken: Bool { failure != nil || closed != nil }

    func throwIfBroken() throws {
        if let reason = failure ?? closed { throw RowFailure(reason) }
    }

    func fail(_ reason: String) {
        failure = failure ?? reason
    }

    func streamEnded() {
        closed = closed ?? "stream ended"
    }

    func summary(held: Int) -> String {
        "replay=\(replay?.rawValue ?? "none") chunks=\(chunks) replayBytes=\(replayBytes) offset=\(offset.map(String.init) ?? "none") grid=\(grid ?? "none") held=\(held)s"
    }

    func ingest(_ event: WireEvent) {
        switch event {
        case .closed(let code, let reason):
            closed = "closed code=\(code) reason=\(reason.prefix(40))"
        case .message(.text):
            failure = failure ?? "unexpected text frame"
        case .message(.binary(let data)):
            ingest(frame: data)
        }
    }

    private func ingest(frame data: Data) {
        let frame: ServerFrame
        do {
            frame = try ServerFrame.decode(data)
        } catch {
            tracker.invalidate()
            failure = failure ?? Self.name(error)
            return
        }
        switch frame {
        case .grid(let cols, let rows): grid = "\(cols)x\(rows)"
        case .output(let payload):
            if offset == nil {
                chunks += 1
                replayBytes += payload.count
            }
        case .meta(let meta): if let mode = meta.replay { replay = mode }
        case .pong: pongs += 1
        case .title, .preview, .unknown: break
        }
        if tracker.apply(frame, hasRendered: false) == .replayComplete {
            if replay == nil { failure = failure ?? "offset meta without replay meta" }
            offset = tracker.offset
        }
    }

    private static func name(_ error: Error) -> String {
        guard let error = error as? RelayDecodeError else { return "error: \(type(of: error))" }
        switch error {
        case .empty: return "emptyFrame"
        case .truncated(let type): return "truncatedFrame type=\(type)"
        case .badMeta: return "badMeta"
        case .badTitle: return "badTitle"
        case .badGrid: return "badGrid"
        }
    }
}
#endif
