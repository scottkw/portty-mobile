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
        return self
    }

    private var openingOutput: String {
        switch kind {
        case .shell, .build, .server: "Welcome to the Portty demo. Type help to see what works.\r\n" + Self.prompt
        }
    }

    public func send(_ message: WireMessage) throws {
        guard !closed else { throw MacBackendError.unreachable(.connectionLost) }
        guard case .binary(let data) = message, let type = data.first else { return }
        let payload = Array(data.dropFirst())
        switch type {
        case 0x12:
            frame([0x04])
        case 0x10:
            typed(payload)
        default:
            break
        }
    }

    public func close() {
        guard !closed else { return }
        closed = true
        continuation.yield(.closed(code: 1000, reason: ""))
        continuation.finish()
    }

    // MARK: Line editor

    private func typed(_ bytes: [UInt8]) {
        var echo: [UInt8] = []
        for byte in bytes {
            // CR LF is one Return.
            defer { afterCR = byte == 0x0d }
            switch byte {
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
        default: return "\(command): not available in Demo Mode. Type help to see what works.\r\n"
        }
    }

    private func frame(_ bytes: [UInt8]) {
        guard !closed else { return }
        continuation.yield(.message(.binary(Data(bytes))))
    }

    private func terminated() {
        closed = true
    }
}
