import Foundation
import Testing
@testable import PorttyKit

/// Demo Mode's built-in Macs and terminal (plan 05-01, STORE-03).
@Suite("DemoMacTests", .timeLimit(.minutes(1)))
struct DemoMacTests {
    private static let fixedDate = Date(timeIntervalSince1970: 1_796_000_000)
    private let clock = ManualClock()

    private func backend() -> DemoMacBackend {
        DemoMacBackend(script: DemoMac.studioScript, clock: clock, now: { Self.fixedDate })
    }

    private struct Reader {
        var iterator: AsyncThrowingStream<WireEvent, Error>.Iterator

        init(_ connection: any WireConnection) { iterator = connection.events.makeAsyncIterator() }

        mutating func next() async throws -> Data {
            guard case .message(.binary(let data))? = try await iterator.next() else { throw MacBackendError.notShared }
            return data
        }

        /// The next frame's output text; fails on any other frame type.
        mutating func output() async throws -> String {
            let frame = try await next()
            #expect(frame.first == 0x01, "expected output, got type \(frame.first ?? 0)")
            return String(decoding: frame.dropFirst(), as: UTF8.self)
        }
    }

    private struct Opened {
        var connection: any WireConnection
        var reader: Reader
        var output: String
        var offset: UInt64
    }

    /// Opens a session and reads the opening: host grid, full-replay meta, output, offset meta.
    private func open(_ session: DemoSession, on backend: DemoMacBackend? = nil) async throws -> Opened {
        let backend = backend ?? self.backend()
        let cap = try await backend.mintSessionCap(sessionID: session.rawValue)
        let connection = try await backend.openTerminal(sessionID: session.rawValue, cap: cap, resume: 1234)
        var reader = Reader(connection)
        #expect(try ServerFrame.decode(try await reader.next()) == .grid(cols: 80, rows: 24))
        #expect(try ServerFrame.decode(try await reader.next()) == .meta(MetaPayload(replay: .full)))
        let output = try await reader.output()
        guard case .meta(let meta) = try ServerFrame.decode(try await reader.next()), let offset = meta.offset else {
            Issue.record("no offset meta")
            return Opened(connection: connection, reader: reader, output: output, offset: 0)
        }
        return Opened(connection: connection, reader: reader, output: output, offset: offset)
    }

    /// Types `line` and Return, and returns the output up to and including the next prompt.
    private func run(_ line: String, in opened: inout Opened) async throws -> String {
        for frame in ClientFrame.input(Data((line + "\r").utf8)) { try await opened.connection.send(.binary(frame)) }
        var text = ""
        while !text.hasSuffix(DemoShellConnection.prompt) { text += try await opened.reader.output() }
        return text
    }

    // MARK: Hosts

    @Test func studioHasThreeSessionsAndTheDesktop() async throws {
        let probe = try await DemoMac.backend(for: MacHost(DemoMac.studio)).probe()
        #expect(probe.sessions.map(\.name) == ["build", "shell", "server"])
        #expect(probe.desktopAlways)
    }

    @Test func laptopSharesNothing() async throws {
        let probe = try await DemoMac.backend(for: MacHost(DemoMac.laptop)).probe()
        #expect(probe.sessions.isEmpty)
        #expect(!probe.desktopAlways)
    }

    @Test func directoryListsOnlyTheTwoDemoMacs() async throws {
        let hosts = TailscaleDeviceList.macCandidates(try await DemoMac.directory.devices()).hosts
        #expect(hosts.map(\.fqdn) == [DemoMac.studio, DemoMac.laptop])
    }

    @Test func serverIsReadOnlyAndTheOthersWritable() async throws {
        let backend = backend()
        for session in DemoSession.allCases {
            let cap = try await backend.mintSessionCap(sessionID: session.rawValue)
            let info = try await backend.sessionInfo(sessionID: session.rawValue, cap: cap)
            #expect(info.isReadOnly == (session == .server), "\(session)")
        }
    }

    @Test func wrongCapIsRefused() async {
        await #expect(throws: MacBackendError.handshakeRefused(status: 403, porttyMarker: true)) {
            try await backend().openTerminal(sessionID: "shell", cap: Capability(token: "wrong"), resume: nil)
        }
    }

    // MARK: Shell

    @Test func shellGreetsThenPrompts() async throws {
        let opened = try await open(.shell)
        #expect(opened.output == "Welcome to the Portty demo. Type help to see what works.\r\n" + DemoShellConnection.prompt)
        #expect(opened.offset == UInt64(opened.output.utf8.count + 1))
    }

    static let commands: [(String, String)] = [
        ("help", "Commands in Demo Mode: help, ls, date, clear. On a real Mac, any command works.\r\n"),
        ("ls", "notes.txt  projects  readme.md\r\n"),
        ("foo", "foo: not available in Demo Mode. Type help to see what works.\r\n"),
        ("foo --bar", "foo: not available in Demo Mode. Type help to see what works.\r\n"),
        ("", ""),
        ("clear", "\u{1b}[H\u{1b}[2J"),
    ]

    @Test(arguments: commands)
    func cannedCommand(_ input: String, _ expected: String) async throws {
        var opened = try await open(.shell)
        let text = try await run(input, in: &opened)
        // The typed characters echo, then CRLF, the command's output and a new prompt.
        #expect(text == input + "\r\n" + expected + DemoShellConnection.prompt)
    }

    @Test func datePrintsTheInjectedTime() async throws {
        var opened = try await open(.shell)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE MMM d HH:mm:ss zzz yyyy"
        let text = try await run("date", in: &opened)
        #expect(text == "date\r\n" + formatter.string(from: Self.fixedDate) + "\r\n" + DemoShellConnection.prompt)
    }

    @Test func backspaceErasesOneCharacter() async throws {
        var opened = try await open(.shell)
        let text = try await run("lsx\u{7f}", in: &opened)
        #expect(text == "lsx\u{8} \u{8}\r\nnotes.txt  projects  readme.md\r\n" + DemoShellConnection.prompt)
    }

    // MARK: Build

    @Test func buildReplaysALongLogThenPrompts() async throws {
        var opened = try await open(.build)
        let lines = opened.output.components(separatedBy: "\r\n")
        #expect(lines.count >= 200)
        #expect(opened.output.contains("Compiling module 3 of 12: networking"))
        #expect(opened.output.contains("\u{1b}[33mwarning:"))
        #expect(opened.output.hasSuffix("\u{1b}[32mBuild succeeded in 42.1 s\u{1b}[0m\r\n" + DemoShellConnection.prompt))
        #expect(opened.offset == UInt64(opened.output.utf8.count + 1))
        #expect(try await run("ls", in: &opened).contains("notes.txt  projects  readme.md"))
    }

    // MARK: Server

    @Test func serverAppendsARequestLineEveryTwoSeconds() async throws {
        var opened = try await open(.server)
        var tracker = ResumeTracker()
        _ = tracker.apply(.meta(MetaPayload(offset: opened.offset)), hasRendered: false)
        #expect(!opened.output.contains(DemoShellConnection.prompt))
        await clock.advance(by: .seconds(2))
        let line = try await opened.reader.output()
        #expect(line == "GET /status 200 4 ms\r\n")
        _ = tracker.apply(.output(Data(line.utf8)), hasRendered: true)
        // The Mac's unit: every output frame's bytes plus its type byte.
        #expect(tracker.offset == UInt64(opened.output.utf8.count + 1 + line.utf8.count + 1))
        await clock.advance(by: .seconds(2))
        #expect(try await opened.reader.output() == "GET /status 200 4 ms\r\n")
    }

    @Test func serverStopsAfterClose() async throws {
        let opened = try await open(.server)
        await opened.connection.close()
        await clock.advance(by: .seconds(4))
        #expect(clock.sleeperCount == 0)
        await #expect(throws: MacBackendError.unreachable(.connectionLost)) {
            try await opened.connection.send(.binary(ClientFrame.ping))
        }
    }

    // MARK: Liveness and grid

    @Test func pingGetsExactlyOnePong() async throws {
        var opened = try await open(.shell)
        try await opened.connection.send(.binary(ClientFrame.ping))
        try await opened.connection.send(.binary(ClientFrame.input(Data("x".utf8))[0]))
        #expect(try await opened.reader.next() == Data([0x04]))
        // The echo comes next, so no second pong was sent.
        #expect(try await opened.reader.output() == "x")
    }

    static let claims: [(UInt16, UInt16, UInt16, UInt16)] = [
        (100, 30, 100, 30),
        (5, 1, 20, 5),
        (999, 999, 500, 200),
    ]

    @Test(arguments: claims)
    func claimMovesTheGrid(_ cols: UInt16, _ rows: UInt16, _ wantCols: UInt16, _ wantRows: UInt16) async throws {
        var opened = try await open(.shell)
        try await opened.connection.send(.binary(ClientFrame.claimResize(cols: cols, rows: rows)))
        #expect(try ServerFrame.decode(try await opened.reader.next()) == .grid(cols: wantCols, rows: wantRows))
    }

    @Test func reportWithoutClaimLeavesTheGrid() async throws {
        var opened = try await open(.shell)
        try await opened.connection.send(.binary(ClientFrame.reportResize(cols: 100, rows: 30)))
        try await opened.connection.send(.binary(ClientFrame.ping))
        #expect(try await opened.reader.next() == Data([0x04]))
    }

    @Test func reopeningReplaysInFullAgain() async throws {
        let backend = backend()
        var first = try await open(.shell, on: backend)
        _ = try await run("help", in: &first)
        await first.connection.close()
        let second = try await open(.shell, on: backend)
        #expect(second.output == first.output)
        #expect(second.offset == first.offset)
    }

    @Test func unscriptedInputNeverFails() async throws {
        var opened = try await open(.shell)
        try await opened.connection.send(.text("hello"))
        try await opened.connection.send(.binary(Data([0x13, 0x01])))
        try await opened.connection.send(.binary(Data([0x10, 0x1b, 0x5b, 0x41, 0x03])))  // Up arrow, Ctrl+C
        try await opened.connection.send(.binary(ClientFrame.ping))
        #expect(try await opened.reader.next() == Data([0x04]))
    }
}
