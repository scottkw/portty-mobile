import Foundation
import SwiftTerm
import Testing

// Renderer conformance: SwiftTerm, fed the Mac's own replay vectors (vendored v2.0.1 frontend
// fixtures), must produce the screens the Mac's web terminal is tested against. The comparisons
// follow frontend/src/lib/__tests__/replayFidelity.test.ts. A case SwiftTerm does not match is
// listed in `knownIssues` below and reported; a comparison is never loosened to make a case pass.

// MARK: - Fixture schemas

struct XY: Decodable, Equatable, Sendable { let x: Int; let y: Int }

struct RisCase: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let cols: Int
    let rows: Int
    let replay: String
    let screen: [String]
    let cursor: XY
    let historyTail: [String]
    let live: String
    let cursorAfter: XY
    var testDescription: String { name }
}

private struct WrappedFixture: Decodable, Sendable {
    let cols: Int
    let rows: Int
    let replay: String
    let screen: [String]
    let cursor: XY
    let historyTail: [String]
    let live: String
    let screenAfter: [String]
    let cursorAfter: XY
}

private struct SoftwrapFixture: Decodable, Sendable {
    let cols: Int
    let rows: Int
    let replay: String
    let longRow: Int
    let longText: String
    let eqRow: Int
    let screenLongRow: Int
    let screenLongText: String
}

struct CharsetCase: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let cols: Int
    let rows: Int
    let host: String
    let replay: String
    let live: String
    let want: String
    let osc8: [String]
    var testDescription: String { name }
}

private final class BundleToken {}

private func loadFixture<T: Decodable>(_ name: String, as type: T.Type = T.self) -> T {
    guard let url = Bundle(for: BundleToken.self).url(forResource: name, withExtension: "json"),
          let data = try? Data(contentsOf: url),
          let value = try? JSONDecoder().decode(T.self, from: data)
    else { fatalError("fixture \(name).json missing from the test bundle or not decodable") }
    return value
}

private enum Fixtures {
    static let ris: [RisCase] = loadFixture("ris-replay")
    static let wrapped: WrappedFixture = loadFixture("wrapped-replay")
    static let softwrap: SoftwrapFixture = loadFixture("softwrap-replay")
    static let charset: [CharsetCase] = loadFixture("charset-link-replay")
}

// MARK: - Known renderer findings (key: "<file>/<case>/<replay|live>")

private let knownIssues: [String: String] = [:]

private func known(_ key: String, _ body: () throws -> Void) rethrows {
    if let why = knownIssues[key] {
        withKnownIssue(Comment(rawValue: "\(key): \(why)"), body)
    } else {
        try body()
    }
}

// MARK: - Headless terminal

private struct BadBase64: Error {}

private final class Replayer {
    private final class NoopDelegate: TerminalDelegate {
        func send(source: Terminal, data: ArraySlice<UInt8>) {}
    }

    private let delegate = NoopDelegate() // Terminal holds its delegate weakly
    let terminal: Terminal

    init(cols: Int, rows: Int) {
        terminal = Terminal(delegate: delegate, options: TerminalOptions(cols: cols, rows: rows, scrollback: 10000))
    }

    func feed(_ base64: String) throws {
        guard let data = Data(base64Encoded: base64) else { throw BadBase64() }
        terminal.feed(byteArray: [UInt8](data))
    }

    // The reading the Mac test uses (its lines() helper): xterm.js translateToString shows an empty
    // cell as a space and has no cell after a wide character; trailing spaces are then dropped.
    private func text(_ line: BufferLine?) -> String {
        guard let line else { return "" }
        return line.translateToString(trimRight: true, skipNullCellsFollowingWide: true)
            .replacingOccurrences(of: "\0", with: " ")
            .replacingOccurrences(of: " +$", with: "", options: .regularExpression)
    }

    func row(_ i: Int) -> String { text(terminal.getScrollInvariantLine(row: i)) }
    var screen: [String] { (0..<terminal.rows).map { text(terminal.getLine(row: $0)) } }
    // xterm.js reports a pending wrap as x == cols; the Mac test clamps to cols - 1, so do the same.
    var cursor: XY { XY(x: min(terminal.buffer.x, terminal.cols - 1), y: terminal.buffer.y) }
    func history(_ count: Int) -> [String] {
        let base = terminal.buffer.yDisp
        return (base - count..<base).map(row)
    }
    func isWrapped(_ i: Int) -> Bool { terminal.getScrollInvariantLine(row: i)?.isWrapped ?? false }
}

// MARK: - Tests

@Suite("SwiftTermReplayTests")
struct SwiftTermReplayTests {
    // ris-replay.json (four cases)

    @Test("ris-replay: replay screen, cursor and history", arguments: Fixtures.ris)
    func risReplay(_ c: RisCase) throws {
        try known("ris-replay/\(c.name)/replay") {
            let r = Replayer(cols: c.cols, rows: c.rows)
            try r.feed(c.replay)
            #expect(r.screen == c.screen)
            #expect(r.cursor == c.cursor)
            if !c.historyTail.isEmpty { #expect(r.history(c.historyTail.count) == c.historyTail) }
        }
    }

    @Test("ris-replay: cursor after live bytes", arguments: Fixtures.ris)
    func risLive(_ c: RisCase) throws {
        try known("ris-replay/\(c.name)/live") {
            let r = Replayer(cols: c.cols, rows: c.rows)
            try r.feed(c.replay)
            try r.feed(c.live)
            #expect(r.cursor == c.cursorAfter)
        }
    }

    // wrapped-replay.json (one object)

    @Test("wrapped-replay: replay screen, cursor and history")
    func wrappedReplay() throws {
        let f = Fixtures.wrapped
        try known("wrapped-replay/wrapped/replay") {
            let r = Replayer(cols: f.cols, rows: f.rows)
            try r.feed(f.replay)
            #expect(r.screen == f.screen)
            #expect(r.cursor == f.cursor)
            #expect(r.history(f.historyTail.count) == f.historyTail)
        }
    }

    @Test("wrapped-replay: screen and cursor after live redraw")
    func wrappedLive() throws {
        let f = Fixtures.wrapped
        try known("wrapped-replay/wrapped/live") {
            let r = Replayer(cols: f.cols, rows: f.rows)
            try r.feed(f.replay)
            try r.feed(f.live)
            #expect(r.screen == f.screenAfter)
            #expect(r.cursor == f.cursorAfter)
        }
    }

    // softwrap-replay.json (one object, three checks)

    @Test("softwrap-replay: wrapped continuation rows", arguments: ["history long row", "exact-width row", "screen long row"])
    func softwrapReplay(_ check: String) throws {
        let f = Fixtures.softwrap
        try known("softwrap-replay/\(check)/replay") {
            let r = Replayer(cols: f.cols, rows: f.rows)
            try r.feed(f.replay)
            switch check {
            case "history long row":
                #expect(r.isWrapped(f.longRow + 1))
                #expect(r.row(f.longRow) + r.row(f.longRow + 1) == f.longText)
            case "exact-width row":
                #expect(r.row(f.eqRow) == String(repeating: "=", count: f.cols))
                #expect(!r.isWrapped(f.eqRow + 1))
            default:
                #expect(r.isWrapped(f.screenLongRow + 1))
                #expect(r.row(f.screenLongRow) + r.row(f.screenLongRow + 1) == f.screenLongText)
            }
        }
    }

    // charset-link-replay.json (seven cases)

    @Test("charset-link-replay: replayed screen equals the host's screen", arguments: Fixtures.charset)
    func charsetReplay(_ c: CharsetCase) throws {
        try known("charset-link-replay/\(c.name)/replay") {
            let host = Replayer(cols: c.cols, rows: c.rows)
            try host.feed(c.host)
            let r = Replayer(cols: c.cols, rows: c.rows)
            try r.feed(c.replay)
            #expect(r.screen == host.screen)
            #expect(r.cursor == host.cursor)
        }
    }

    @Test("charset-link-replay: live bytes continue in the host's charset and link", arguments: Fixtures.charset)
    func charsetLive(_ c: CharsetCase) async throws {
        let host = Replayer(cols: c.cols, rows: c.rows)
        try host.feed(c.host)
        try host.feed(c.live)

        let r = Replayer(cols: c.cols, rows: c.rows)
        let seen = OscLog()
        let observation = r.terminal.observeOscEvents(codes: [8]) { seen.add(String(decoding: $0.payload, as: UTF8.self)) }
        let sentinel = r.terminal.observeOscEvents(codes: [7777]) { _ in seen.markDone() }
        try r.feed(c.replay)
        try r.feed(c.live)
        r.terminal.feed(text: "\u{1b}]7777;\u{7}")
        try await seen.waitUntilDone() // events are delivered on a private serial queue, in order
        withExtendedLifetime((observation, sentinel)) {}

        known("charset-link-replay/\(c.name)/live") {
            #expect(r.screen == host.screen)
            #expect(r.cursor == host.cursor)
            #expect(r.screen.joined(separator: "\n").contains(c.want))
            #expect(seen.events == c.osc8)
            // Every OSC 8 SwiftTerm parses must also resolve as a link target on the cells it covers.
            let uri = c.osc8.compactMap { $0.split(separator: ";", maxSplits: 1).last.map(String.init) }.first { $0.count > 1 }
            #expect((uri != nil) == !c.osc8.isEmpty)
            if let uri,
               let line = r.screen.firstIndex(where: { $0.contains(c.want) }),
               let range = r.screen[line].range(of: c.want) {
                let start = r.screen[line].distance(from: r.screen[line].startIndex, to: range.lowerBound)
                for col in start..<start + c.want.count {
                    let target = r.terminal.link(at: .screen(Position(col: col, row: line)), mode: .explicitOnly)
                    #expect(target == uri, "link target at col \(col)")
                }
            }
        }
    }
}

private final class OscLog: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var done = false

    func add(_ event: String) { lock.withLock { log.append(event) } }
    func markDone() { lock.withLock { done = true } }
    var events: [String] { lock.withLock { log } }

    func waitUntilDone() async throws {
        for _ in 0..<500 {
            if lock.withLock({ done }) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("OSC event delivery did not complete within 5 s")
    }
}
