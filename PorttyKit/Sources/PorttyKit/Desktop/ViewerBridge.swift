import Foundation
import OSLog

// Bridge contract v1 with the bundled viewer page (DesktopViewer/src/bridge/bridge.ts). Every message is a JSON
// string. Signalling frames are relayed as untouched text: never decoded through the typed signal codec, which drops keys it
// does not know (03-RESEARCH Anti-Patterns). No message carries a capability or a Mac URL (CONTEXT D-06).

public enum ViewerBridgeError: Error, Equatable {
    case tooLarge
    case malformed
    case version
    case unknownType
}

/// A message from the page.
public enum ViewerInbound: Sendable, Equatable {
    case ready
    case signalOpen(n: Int)
    case signalSend(n: Int, frame: String)
    case signalClose(n: Int, code: Int)
    case check
    case beforeRedial
    /// `json` is the event's `d` object, re-serialized.
    case event(name: String, json: String)

    /// A copy's clip event carries up to 1 MiB of the Mac's text, which JSON escaping can grow up to six times.
    static let maximumSize = 8 << 20

    /// Errors never carry the input text (a frame may hold clipboard contents).
    public static func decode(_ text: String) throws(ViewerBridgeError) -> ViewerInbound {
        guard text.utf8.count <= maximumSize else { throw .tooLarge }
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let fields = object as? [String: Any],
              let type = fields["t"] as? String
        else { throw .malformed }
        guard integer(fields["v"]) == 1 else { throw .version }
        switch type {
        case "ready": return .ready
        case "check": return .check
        case "beforeRedial": return .beforeRedial
        case "signal.open":
            guard let n = integer(fields["n"]) else { throw .malformed }
            return .signalOpen(n: n)
        case "signal.send":
            guard let n = integer(fields["n"]), let frame = fields["frame"] as? String else { throw .malformed }
            return .signalSend(n: n, frame: frame)
        case "signal.close":
            guard let n = integer(fields["n"]), let code = integer(fields["code"]) else { throw .malformed }
            return .signalClose(n: n, code: code)
        case "event":
            guard let name = fields["e"] as? String, let d = fields["d"] as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys])
            else { throw .malformed }
            return .event(name: name, json: String(decoding: data, as: UTF8.self))
        default:
            throw .unknownType
        }
    }

    /// A JSON integer only: JSONSerialization turns `true` into an NSNumber too, and 1.5 must not pass as 1.
    static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double == double.rounded(), let int = Int(exactly: double) else { return nil }
        return int
    }
}

/// A message to the page.
public enum ViewerOutbound: Sendable, Equatable {
    case signalOpened(n: Int)
    /// `text` is the Mac's frame, untouched.
    case signalFrame(n: Int, text: String)
    case signalClosed(n: Int, code: Int)
    /// `json` is a JSON object whose keys become the command's arguments, for example `init` with `{"debug":true}`.
    case command(name: String, json: String)

    public func encode() -> String {
        var fields: [String: Any]
        switch self {
        case .signalOpened(let n):
            fields = ["t": "signal", "k": "opened", "n": n]
        case .signalFrame(let n, let text):
            fields = ["t": "signal", "k": "frame", "n": n, "text": text]
        case .signalClosed(let n, let code):
            fields = ["t": "signal", "k": "close", "n": n, "code": code]
        case .command(let name, let json):
            // Native code builds these arguments; anything but an object is a programming error.
            guard let arguments = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else {
                preconditionFailure("viewer command arguments must be a JSON object")
            }
            fields = arguments
            fields["t"] = "cmd"
            fields["c"] = name
        }
        fields["v"] = 1
        // Every value above is a String, Int or a JSONSerialization result, so this cannot fail.
        let data = try! JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}

/// The native end of the page's signalling transport: one Mac `/desktop/ws` connection at a time, tagged with the
/// page's generation `n`. Messages for any other generation are ignored. Reconnect timing stays in the page
/// (03-RESEARCH Pattern 6); this actor only opens, relays and reports the close.
///
/// Each open mints a fresh capability as a local of `connect()`; none is stored, so none outlives its open and none
/// can reach an event, an error or the page (CONTEXT D-06, T-03-01). In guest mode nothing is minted: the link's own
/// token goes only to `openGuestSignal`.
public actor DesktopSignalRelay {
    public nonisolated let events: AsyncStream<ViewerOutbound>

    /// Why the last open failed, for the page's `check` (nil after a successful open).
    public private(set) var lastOpenFailure: MacBackendError?

    private let continuation: AsyncStream<ViewerOutbound>.Continuation
    private let backend: any MacBackend
    private let mode: DesktopMode
    private var current: Int?
    /// The relay's own identity for each start; the page's `n` restarts at 1 after a reload, this never repeats (IN-01).
    private var serial = 0
    private var currentSerial: Int?
    private var wire: (any WireConnection)?
    private var pumpTask: Task<Void, Never>?
    private var openTask: Task<Void, Never>?

    private static let log = Logger(subsystem: "app.portty.mobile", category: "desktop")

    public init(backend: any MacBackend, mode: DesktopMode = .own) {
        let (stream, continuation) = AsyncStream<ViewerOutbound>.makeStream()
        self.events = stream
        self.continuation = continuation
        self.backend = backend
        self.mode = mode
    }

    deinit { continuation.finish() }

    /// Ends any previous generation and claims `n` at once, then opens the Mac's signalling for it without waiting
    /// (WR-03): a newer start or `closeAll` supersedes an open still in flight. Emits `signalOpened(n)` and the Mac's
    /// frames, or `signalClosed(n, 1006)` when the open fails; a superseded open emits nothing.
    public func start(n: Int) {
        openTask?.cancel()
        let old = detach()
        serial += 1
        let mine = serial
        current = n
        currentSerial = mine
        lastOpenFailure = nil
        openTask = Task { [weak self] in
            await old?.close()
            await self?.attempt(n: n, serial: mine)
        }
    }

    /// Starts generation `n` and waits for its outcome.
    public func open(n: Int) async {
        start(n: n)
        await openTask?.value
    }

    /// Ends any generation, open or still opening, whatever its n. Later starts still work (the screen may come back).
    public func closeAll() async {
        openTask?.cancel()
        openTask = nil
        await end()
    }

    private func attempt(n: Int, serial: Int) async {
        let opened: any WireConnection
        do {
            opened = try await connect()
        } catch {
            guard currentSerial == serial else { return }
            current = nil
            currentSerial = nil
            lastOpenFailure = error as? MacBackendError
            Self.log.info("desktop signal open failed, generation \(n)")
            continuation.yield(.signalClosed(n: n, code: 1006))
            return
        }
        // The page moved on, or everything was closed, while this open was in flight.
        guard currentSerial == serial else {
            await opened.close()
            return
        }
        wire = opened
        continuation.yield(.signalOpened(n: n))
        pumpTask = Task { await self.pump(opened, serial: serial, n: n) }
    }

    public func send(n: Int, frame: String) async {
        guard current == n, let wire else { return }
        // A failed send means the socket is gone; its close arrives on the events stream, which reports it.
        try? await wire.send(.text(frame))
    }

    /// shortcut: WireConnection.close() takes no code, so the page's code is not sent to the Mac; add one if the Mac ever reads it.
    public func close(n: Int, code: Int) async {
        guard current == n else { return }
        await end()
    }

    /// A 401 refusal re-mints and reopens exactly once (CONTEXT D-06, T-03-43); a second one, or any other
    /// failure, is final until the page opens again. A guest's token cannot be re-minted, so its 401 is final at once.
    private func connect() async throws -> any WireConnection {
        switch mode {
        case .guest(let link): return try await backend.openGuestSignal(link: link)
        // The demo page posts no signal.open; if one ever came, nothing is minted or opened.
        case .demo: throw MacBackendError.unsupported("demo desktop has no signalling")
        case .own: break
        }
        do {
            return try await mintAndOpen()
        } catch MacBackendError.handshakeRefused(status: 401?, _) {
            return try await mintAndOpen()
        }
    }

    private func mintAndOpen() async throws -> any WireConnection {
        let cap = try await backend.mintDesktopCap()
        // LiveMacBackend sets the byte-exact Origin (CONTEXT D-05).
        return try await backend.openDesktopSignal(cap: cap)
    }

    private func end() async {
        await detach()?.close()
    }

    /// Forgets the current generation and returns its socket for the caller to close.
    private func detach() -> (any WireConnection)? {
        current = nil
        currentSerial = nil
        pumpTask?.cancel()
        pumpTask = nil
        let old = wire
        wire = nil
        return old
    }

    private func pump(_ wire: any WireConnection, serial: Int, n: Int) async {
        do {
            for try await event in wire.events {
                guard currentSerial == serial else { return }
                switch event {
                case .message(.text(let text)):
                    continuation.yield(.signalFrame(n: n, text: text))
                case .message(.binary):
                    continue // protocol v1 is JSON text frames only
                case .closed(let code, _):
                    finish(serial: serial, n: n, code: code)
                    return
                }
            }
            finish(serial: serial, n: n, code: 1006)
        } catch {
            finish(serial: serial, n: n, code: 1006)
        }
    }

    private func finish(serial: Int, n: Int, code: Int) {
        guard currentSerial == serial else { return }
        current = nil
        currentSerial = nil
        wire = nil
        pumpTask = nil
        Self.log.info("desktop signal closed, generation \(n), code \(code)")
        continuation.yield(.signalClosed(n: n, code: code))
    }
}
