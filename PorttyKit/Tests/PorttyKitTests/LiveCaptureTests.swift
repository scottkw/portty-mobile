import Foundation
import Testing
@testable import PorttyKit

/// Frames recorded from the running Portty 2.0.1 by scripts/capture-fixtures.swift (provenance in Fixtures/README.md).
@Suite("LiveCaptureTests")
struct LiveCaptureTests {
    struct Row: Decodable {
        let scenario: String
        let dir: String
        let hex: String?
        let text: String?
        let resume: UInt64?
        let close: Int?
        let reason: String?

        var frame: Data? { get throws { try hex.map(Fixtures.hex) } }
    }

    private static let tag = "mac-v2.0.1"

    private static func load(_ file: String) throws -> (jsonl: String, rows: [Row]) {
        let jsonl = String(decoding: try Fixtures.data(tag, file), as: UTF8.self)
        let rows = try jsonl.split(separator: "\n").map { try JSONDecoder().decode(Row.self, from: Data($0.utf8)) }
        return (jsonl, rows)
    }

    private func terminal(_ scenario: String) throws -> [Row] {
        try Self.load("live-terminal.jsonl").rows.filter { $0.scenario == scenario }
    }

    private func serverFrames(_ rows: [Row]) throws -> [ServerFrame] {
        try rows.filter { $0.dir == "server" }.compactMap { try $0.frame }.map { try ServerFrame.decode($0) }
    }

    private let scenarios = ["cold-join", "resume-delta", "resume-stale", "resize", "share-stopped"]

    @Test func everyServerFrameDecodesAndNoneIsPreviewOrUnknown() throws {
        for scenario in scenarios {
            let frames = try serverFrames(terminal(scenario))
            #expect(!frames.isEmpty, "\(scenario) has no server frames")
            for frame in frames {
                switch frame {
                case .preview, .unknown: Issue.record("\(scenario) holds a \(frame)")
                default: break
                }
            }
        }
    }

    @Test func coldJoinFollowsTheJoinSequence() throws {
        let frames = try serverFrames(terminal("cold-join"))
        guard case .grid(let cols, let rows)? = frames.first else { Issue.record("first frame is not the grid"); return }
        #expect(cols > 0 && rows > 0)
        guard case .meta(let replay)? = frames.dropFirst().first else { Issue.record("no replay meta after the grid"); return }
        #expect(replay.replay == .full)
        var index = 2
        while index < frames.count, case .output(let payload) = frames[index] {
            #expect(payload.count <= 16384)
            index += 1
        }
        guard index < frames.count, case .meta(let end) = frames[index] else { Issue.record("no offset meta after the chunks"); return }
        #expect(end.offset != nil)
    }

    @Test func trackerOverColdJoinEqualsTheOffsetTheMacReportsOnResume() throws {
        let marker = try #require(try terminal("resume-delta").compactMap(\.resume).first)
        var tracker = ResumeTracker()
        for frame in try serverFrames(terminal("cold-join")) { _ = tracker.apply(frame, hasRendered: false) }
        #expect(tracker.isValid)
        #expect(tracker.offset == marker)

        let delta = try serverFrames(terminal("resume-delta"))
        let replays = delta.compactMap { frame -> ReplayMode? in if case .meta(let m) = frame { m.replay } else { nil } }
        let offsets = delta.compactMap { frame -> UInt64? in if case .meta(let m) = frame { m.offset } else { nil } }
        #expect(replays.first == .delta)
        #expect(offsets.first == marker)
        #expect(tracker.resumeQuery == "resume=\(marker)")
    }

    @Test func staleResumeGetsAFullReplay() throws {
        let marker = try #require(try terminal("resume-stale").compactMap(\.resume).first)
        let delta = try #require(try terminal("resume-delta").compactMap(\.resume).first)
        #expect(marker > delta)
        let replays = try serverFrames(terminal("resume-stale")).compactMap { frame -> ReplayMode? in
            if case .meta(let m) = frame { m.replay } else { nil }
        }
        #expect(replays.first == .full)
    }

    @Test func gridMovesOnlyAfterTheClaimNotAfterTheReport() throws {
        let rows = try terminal("resize")
        let report = try #require(rows.firstIndex { $0.hex == hex(ClientFrame.reportResize(cols: 100, rows: 30)) })
        let claim = try #require(rows.firstIndex { $0.hex == hex(ClientFrame.claimResize(cols: 100, rows: 30)) })
        #expect(report < claim)
        func is100x30(_ row: Row) throws -> Bool {
            guard row.dir == "server", let frame = try row.frame, case .grid(let c, let r) = try ServerFrame.decode(frame) else { return false }
            return c == 100 && r == 30
        }
        for row in rows[report..<claim] { #expect(try !is100x30(row)) }
        #expect(try rows[claim...].contains { try is100x30($0) })
    }

    @Test func shareStoppedCloseIsFinal() throws {
        let close = try #require(try terminal("share-stopped").last)
        #expect(close.close == 1000)
        #expect(TerminalCloseVerdict.classify(code: try #require(close.close), reason: try #require(close.reason)) == .final(.shareStopped))
    }

    @Test func desktopHelloIsValidAndReportsVersion201() throws {
        let rows = try Self.load("live-desktop.jsonl").rows.filter { $0.scenario == "desktop-hello" && $0.dir == "server" }
        let text = try #require(rows.compactMap(\.text).first)
        guard case .hello(let hello) = try SignalMessage.decode(text: text) else { Issue.record("not a hello"); return }
        #expect(try hello.validatedServerHello().version == "v2.0.1")
    }

    @Test func scriptedBackendReplaysTheColdJoinCapture() async throws {
        let (jsonl, rows) = try Self.load("live-terminal.jsonl")
        let script = MacScript(
            probe: MacProbe(sessions: [], desktopAlways: false), sessionCaps: ["s": "cap"], desktopCap: nil,
            terminal: try MacScript.terminalSteps(jsonl: jsonl, scenario: "cold-join"), desktop: [])
        let connection = try await ScriptedMacBackend(script: script)
            .openTerminal(sessionID: "s", cap: Capability(token: "cap"), resume: nil)
        var events = connection.events.makeAsyncIterator()
        for row in rows where row.scenario == "cold-join" {
            if let close = row.close {
                #expect(try await events.next() == .closed(code: close, reason: row.reason ?? ""))
            } else if row.dir == "client" {
                try await connection.send(.binary(try #require(try row.frame)))
            } else {
                #expect(try await events.next() == .message(.binary(try #require(try row.frame))))
            }
        }
    }

    private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
}
