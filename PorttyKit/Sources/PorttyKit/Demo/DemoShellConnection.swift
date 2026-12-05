import Foundation

/// The demo-studio sessions (STORE-03, CONTEXT D-08).
public enum DemoSession: String, CaseIterable, Sendable {
    case build, shell, server
}

/// Demo Mode's terminal socket: answers like a Mac's terminal WebSocket with no Mac and no network. It opens the way
/// Portty v2.0.x does (host grid, full-replay meta, the session's output, then the offset meta that makes the session
/// Live), answers every ping with a pong, and runs a tiny line editor with a few canned commands. Unscripted input
/// never fails the stream.
public actor DemoShellConnection: WireConnection {
    public static let prompt = "demo$ "
    public static let help = "Commands in Demo Mode: help, ls, date, clear. On a real Mac, any command works."

    public nonisolated let events: AsyncThrowingStream<WireEvent, Error>
    private let continuation: AsyncThrowingStream<WireEvent, Error>.Continuation
    private let kind: DemoSession
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date
    private var closed = false
    /// Bytes typed since the last Return.
    private var line: [UInt8] = []
    private var afterCR = false
    /// 1 after ESC, 2 inside a CSI or SS3 sequence: arrow and function keys are swallowed, not echoed.
    private var escape = 0
    private var ticker: Task<Void, Never>?

    public init(kind: DemoSession, clock: any Clock<Duration> = ContinuousClock(), now: @escaping @Sendable () -> Date = Date.init) {
        self.kind = kind
        self.clock = clock
        self.now = now
        let (stream, continuation) = AsyncThrowingStream<WireEvent, Error>.makeStream()
        events = stream
        self.continuation = continuation
        // The consumer cancelling or dropping the stream closes the connection.
        continuation.onTermination = { [weak self] _ in
            Task { await self?.terminated() }
        }
    }

    /// Plays the opening frames (an actor init cannot run isolated code).
    public func started() -> Self {
        frame([0x02, 0x00, 80, 0x00, 24])  // host grid 80 x 24
        frame([0x20] + Array(#"{"replay":"full"}"#.utf8))
        let opening = Array(openingOutput.utf8)
        frame([0x01] + opening)
        // The Mac's unit: whole output frames, type byte included (ResumeTracker).
        frame([0x20] + Array(#"{"offset":\#(opening.count + 1)}"#.utf8))
        if kind == .server { startTicker() }
        return self
    }

    private var openingOutput: String {
        switch kind {
        case .shell: "Welcome to the Portty demo. Type help to see what works.\r\n" + Self.prompt
        case .build: Self.buildLog + Self.prompt
        case .server: Self.serverLog
        }
    }

    /// About 210 lines of a generic build (UI-SPEC: long enough to scroll, find and jump to bottom).
    static let buildLog: String = {
        let areas = ["core", "storage", "networking", "parser", "renderer", "scheduler",
                     "accounts", "cache", "metrics", "search", "sync", "interface"]
        var lines = ["Building sample-app (debug)"]
        for (index, area) in areas.enumerated() {
            lines.append("Compiling module \(index + 1) of 12: \(area)")
            for part in 1...16 {
                lines.append("  compiled \(area)/part\(part < 10 ? "0" : "")\(part).src")
            }
            if index == 3 || index == 8 {
                lines.append("\u{1b}[33mwarning: \(area)/part07.src: value 'count' is never used\u{1b}[0m")
            }
        }
        lines += ["Linking sample-app", "\u{1b}[32mBuild succeeded in 42.1 s\u{1b}[0m"]
        return lines.map { $0 + "\r\n" }.joined()
    }()

    static let liveRequest = "GET /status 200 4 ms\r\n"

    static let serverLog: String = {
        let requests = ["GET /status 200 4 ms", "GET /items 200 12 ms", "POST /items 201 18 ms", "GET /items/42 200 7 ms",
                        "GET /status 200 3 ms", "DELETE /items/7 204 9 ms", "GET /missing 404 2 ms", "GET /status 200 4 ms"]
        return (["Sample server listening on port 8080"] + requests).map { $0 + "\r\n" }.joined()
    }()

    /// The server's live line every 2 s until the connection closes.
    private func startTicker() {
        let clock = clock
        ticker = Task { [weak self] in
            while true {
                do { try await clock.sleep(for: .seconds(2)) } catch { return }
                guard let self, await self.tick() else { return }
            }
        }
    }

    private func tick() -> Bool {
        guard !closed else { return false }
        frame([0x01] + Array(Self.liveRequest.utf8))
        return true
    }

    public func send(_ message: WireMessage) throws {
        guard !closed else { throw MacBackendError.unreachable(.connectionLost) }
        guard case .binary(let data) = message, let type = data.first else { return }
        let payload = Array(data.dropFirst())
        switch type {
        case 0x12:
            frame([0x04])
        case 0x10 where kind != .server:
            typed(payload)
        case 0x11 where payload.count >= 5 && payload[4] & 0x01 != 0:
            // A claim moves the grid like a real PTY, so pinch works; a plain report never does.
            let cols = min(max(UInt16(payload[0]) << 8 | UInt16(payload[1]), 20), 500)
            let rows = min(max(UInt16(payload[2]) << 8 | UInt16(payload[3]), 5), 200)
            frame([0x02, UInt8(cols >> 8), UInt8(cols & 0xFF), UInt8(rows >> 8), UInt8(rows & 0xFF)])
        default:
            break
        }
    }

    public func close() {
        guard !closed else { return }
        closed = true
        ticker?.cancel()
        continuation.yield(.closed(code: 1000, reason: ""))
        continuation.finish()
    }

    // MARK: Line editor

    private func typed(_ bytes: [UInt8]) {
        var echo: [UInt8] = []
        for byte in bytes {
            // CR LF is one Return.
            defer { afterCR = byte == 0x0d }
            if escape == 1 {
                escape = byte == 0x5b || byte == 0x4f ? 2 : 0
                continue
            }
            if escape == 2 {
                if (0x40...0x7e).contains(byte) { escape = 0 }
                continue
            }
            switch byte {
            case 0x1b:
                escape = 1
            case 0x0a where afterCR:
                continue
            case 0x0d, 0x0a:
                echo += Array("\r\n".utf8) + Array(run(String(decoding: line, as: UTF8.self)).utf8) + Array(Self.prompt.utf8)
                line = []
            case 0x7f, 0x08:
                guard !line.isEmpty else { continue }
                line.removeLast()
                echo += [0x08, 0x20, 0x08]
            case 0x20...0x7e:
                line.append(byte)
                echo.append(byte)
            default:
                break
            }
        }
        if !echo.isEmpty { frame([0x01] + echo) }
    }

    /// The output of one command line, each line ending in CRLF.
    private func run(_ input: String) -> String {
        let command = input.split(separator: " ").first.map(String.init) ?? ""
        switch command {
        case "": return ""
        case "help": return Self.help + "\r\n"
        case "ls": return "notes.txt  projects  readme.md\r\n"
        case "date":
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "EEE MMM d HH:mm:ss zzz yyyy"
            return formatter.string(from: now()) + "\r\n"
        case "clear": return "\u{1b}[H\u{1b}[2J"
        default: return "\(command): not available in Demo Mode. Type help to see what works.\r\n"
        }
    }

    private func frame(_ bytes: [UInt8]) {
        guard !closed else { return }
        continuation.yield(.message(.binary(Data(bytes))))
    }

    private func terminated() {
        closed = true
        ticker?.cancel()
    }
}
