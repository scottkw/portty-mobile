import Foundation
import SwiftTerm
import Testing

/// SwiftTerm answers terminal queries on its own. Those answers reach the Mac as input frames, and the Mac must never
/// count them as typing, or this viewer would claim the grid (and resize the PTY under other viewers) just by being
/// connected (TERM-05, pure follower).
///
/// Test-only ports of the Mac's typing detector, read at Portty v2.0.x (`~/dev/portty`, read only, never shipped):
/// - `internal/relay/oscabsorb.go`: `InputAbsorber.Filter` (lines 53-159), `completeOSC` / `completeCSI`
///   (lines 161-197) and `IsUserInput` with `scanCSI` / `scanString` (lines 199-294).
/// - `internal/relay/oscabsorb_test.go`: the `autoReplies` vectors (lines 209-235) and the typing vectors of
///   `TestIsUserInput` (lines 237-256).
///
/// Each query is fed alone to a fresh headless `Terminal` (SwiftTerm's `HeadlessTerminal` needs a local process,
/// which iOS does not allow, so the plain `Terminal` with a recording delegate stands in). Every delegate send is one
/// frame, as `TerminalSessionModel` sends it.
@Suite("SwiftTermReplyGateTests")
struct SwiftTermReplyGateTests {
    // MARK: Ports of the Mac's absorber and typing detector

    /// Port of `InputAbsorber`: absorbs OSC 10/11 colour replies and DA1 replies, forwards everything else. Persists
    /// across frames, like the Mac's one absorber per WebSocket subscriber.
    struct InputAbsorber {
        private enum State { case outside, gotEsc, inOSC, inOSCSeenEsc, inCSI }
        private static let maxEnvelopeBytes = 4096
        private var state = State.outside
        private var oscBuf: [UInt8] = []
        private var csiBuf: [UInt8] = []

        mutating func filter(_ input: [UInt8]) -> [UInt8] {
            var out: [UInt8] = []
            for b in input {
                switch state {
                case .outside:
                    if b == 0x1B { state = .gotEsc } else { out.append(b) }
                case .gotEsc:
                    switch b {
                    case UInt8(ascii: "]"):
                        state = .inOSC
                        oscBuf.removeAll()
                    case UInt8(ascii: "["):
                        state = .inCSI
                        csiBuf.removeAll()
                    default:
                        out += [0x1B, b]
                        state = .outside
                    }
                case .inOSC:
                    switch b {
                    case 0x07:
                        completeOSC(&out)
                        state = .outside
                    case 0x1B:
                        state = .inOSCSeenEsc
                    default:
                        if oscBuf.count >= Self.maxEnvelopeBytes {
                            out += [0x1B, UInt8(ascii: "]")] + oscBuf + [b]
                            oscBuf.removeAll()
                            state = .outside
                        } else {
                            oscBuf.append(b)
                        }
                    }
                case .inOSCSeenEsc:
                    if b == UInt8(ascii: "\\") {
                        completeOSC(&out)
                    } else {
                        out += [0x1B, UInt8(ascii: "]")] + oscBuf + [0x1B, b]
                        oscBuf.removeAll()
                    }
                    state = .outside
                case .inCSI:
                    if csiBuf.count >= Self.maxEnvelopeBytes {
                        out += [0x1B, UInt8(ascii: "[")] + csiBuf + [b]
                        csiBuf.removeAll()
                        state = .outside
                        break
                    }
                    csiBuf.append(b)
                    if b >= 0x40, b <= 0x7E {
                        completeCSI(&out)
                        csiBuf.removeAll()
                        state = .outside
                    }
                }
            }
            if state == .gotEsc {
                out.append(0x1B)
                state = .outside
            }
            return out
        }

        private mutating func completeOSC(_ out: inout [UInt8]) {
            let code = oscBuf.split(separator: UInt8(ascii: ";"), maxSplits: 1, omittingEmptySubsequences: false).first ?? []
            if code.elementsEqual("10".utf8) || code.elementsEqual("11".utf8) {
                oscBuf.removeAll()
                return
            }
            out += [0x1B, UInt8(ascii: "]")] + oscBuf + [0x07]
            oscBuf.removeAll()
        }

        private func completeCSI(_ out: inout [UInt8]) {
            if csiBuf.count >= 2, csiBuf.first == UInt8(ascii: "?"), csiBuf.last == UInt8(ascii: "c") { return }
            out += [0x1B, UInt8(ascii: "[")] + csiBuf
        }
    }

    /// Port of `IsUserInput`: whether the filtered bytes hold anything a person typed (which claims the grid).
    static func isUserInput(_ b: [UInt8]) -> Bool {
        var i = 0
        while i < b.count {
            if b[i] != 0x1B { return true }
            if i + 1 >= b.count { return false }
            switch b[i + 1] {
            case UInt8(ascii: "["):
                let (end, user) = scanCSI(b, i + 2)
                if user { return true }
                i = end
            case UInt8(ascii: "]"), UInt8(ascii: "P"), UInt8(ascii: "_"), UInt8(ascii: "^"), UInt8(ascii: "X"):
                i = scanString(b, i + 2)
            case UInt8(ascii: "O"):
                return i + 2 < b.count
            default:
                return true
            }
        }
        return false
    }

    private static func scanCSI(_ b: [UInt8], _ start: Int) -> (end: Int, user: Bool) {
        var j = start
        if j < b.count, b[j] == UInt8(ascii: "M") { return (min(j + 4, b.count), false) }
        var marker = false
        while j < b.count {
            let c = b[j]
            switch c {
            case 0x30...0x3F: marker = marker || c >= UInt8(ascii: "<")
            case 0x20...0x2F: marker = true
            case 0x40...0x7E: return (j + 1, !marker && !Array("RnctyIOMm".utf8).contains(c))
            default: return (j, false)
            }
            j += 1
        }
        return (j, false)
    }

    private static func scanString(_ b: [UInt8], _ start: Int) -> Int {
        var j = start
        while j < b.count {
            if b[j] == 0x07 { return j + 1 }
            if b[j] == 0x1B, j + 1 < b.count {
                return b[j + 1] == UInt8(ascii: "\\") ? j + 2 : j
            }
            j += 1
        }
        return j
    }

    // MARK: The Mac's own vectors

    /// `autoReplies` (oscabsorb_test.go:212-235): never typing.
    static let macAutoReplies = [
        "", "\u{1B}[12;40R", "\u{1B}[>0;276;0c", "\u{1B}[?2004;2$y", "\u{1B}[4;2$y", "\u{1B}[I", "\u{1B}[O",
        "\u{1B}P>|xterm.js\u{1B}\\", "\u{1B}[?0u", "\u{1B}]11;rgb:0000/0000/0000\u{07}", "\u{1B}[<0;10;5M",
        "\u{1B}[<0;10;5m", "\u{1B}[M !!", "\u{1B}[8;24;80t", "\u{1B}[0n",
        "\u{1B}[24;1R", "\u{1B}[>1;10;0c", "\u{1B}[?2026;2$y", "\u{1B}P>|fake-term\u{1B}\\",
        "\u{1B}]10;rgb:ffff/ffff/ffff\u{1B}\\", "\u{1B}[",
    ]

    /// TestIsUserInput's typing list (oscabsorb_test.go:247-250): always typing.
    static let macTyping = [
        "a", "\r", "\u{03}", "\u{7F}", "\u{1B}[A", "\u{1B}[1;5C", "\u{1B}b", "\u{1B}OP", "\u{1B}[3~",
        "\u{1B}[200~pasted\u{1B}[201~", "\u{1B}[97;5u", "\u{1B}[12;40Ra", "\u{1B}[H", "\u{1B}[Z", "é",
        "\u{1B}[?0u" + "x", "\u{1B}P>|xterm.js\u{1B}\\" + "\t",
    ]

    @Test func thePortClassifiesTheMacsVectorsLikeGo() {
        for reply in Self.macAutoReplies {
            #expect(!Self.isUserInput(Array(reply.utf8)), "auto-reply \(reply.debugDescription) must not claim")
        }
        #expect(!Self.isUserInput(Array(Self.macAutoReplies.joined().utf8)))
        for typed in Self.macTyping {
            #expect(Self.isUserInput(Array(typed.utf8)), "\(typed.debugDescription) must claim")
        }
    }

    @Test func theAbsorberDropsColourAndDA1RepliesAndForwardsTheRest() {
        var absorber = InputAbsorber()
        #expect(absorber.filter(Array("\u{1B}]11;rgb:0000/0000/0000\u{1B}\\".utf8)).isEmpty)
        #expect(absorber.filter(Array("\u{1B}[?65;1;9c".utf8)).isEmpty)
        #expect(absorber.filter(Array("\u{1B}[>0;276;0c".utf8)) == Array("\u{1B}[>0;276;0c".utf8))
        #expect(absorber.filter(Array("a\u{1B}".utf8)) == Array("a\u{1B}".utf8))
        // The malformed-OSC round trip (TestInputAbsorber_R2).
        let malformed = Array("\u{1B}]11;rgb:cccc\u{1B}A".utf8)
        #expect(absorber.filter(malformed) == malformed)
    }

    // MARK: SwiftTerm's replies

    private final class Recorder: TerminalDelegate {
        var frames: [[UInt8]] = []
        func send(source: Terminal, data: ArraySlice<UInt8>) { frames.append(Array(data)) }
    }

    private static let esc = "\u{1B}"
    private static let st = "\u{1B}\\"

    /// The 40 query types from RESEARCH (key finding 5), each fed alone.
    static let queries: [(name: String, bytes: String)] = [
        ("DA1", "\(esc)[c"),
        ("DA1 0", "\(esc)[0c"),
        ("DA2", "\(esc)[>c"),
        ("DA3", "\(esc)[=c"),
        ("DSR status", "\(esc)[5n"),
        ("CPR", "\(esc)[6n"),
        ("DECXCPR", "\(esc)[?6n"),
        ("DSR printer", "\(esc)[?15n"),
        ("DSR UDK", "\(esc)[?25n"),
        ("DSR keyboard", "\(esc)[?26n"),
        ("DSR locator", "\(esc)[?55n"),
        ("DSR colour scheme", "\(esc)[?996n"),
        ("XTVERSION", "\(esc)[>q"),
        ("kitty keyboard flags", "\(esc)[?u"),
        ("DECRQM insert", "\(esc)[4$p"),
        ("DECRQM bracketed paste", "\(esc)[?2004$p"),
        ("DECRQM synchronized output", "\(esc)[?2026$p"),
        ("DECRQM SGR mouse", "\(esc)[?1006$p"),
        ("DECRQM cursor keys", "\(esc)[?1$p"),
        ("OSC 4", "\(esc)]4;1;?\u{07}"),
        ("OSC 10", "\(esc)]10;?\u{07}"),
        ("OSC 11", "\(esc)]11;?\(st)"),
        ("OSC 12", "\(esc)]12;?\u{07}"),
        ("window state", "\(esc)[11t"),
        ("window position", "\(esc)[13t"),
        ("window size pixels", "\(esc)[14t"),
        ("cell size pixels", "\(esc)[16t"),
        ("text area chars", "\(esc)[18t"),
        ("screen chars", "\(esc)[19t"),
        ("icon label", "\(esc)[20t"),
        ("window title", "\(esc)[21t"),
        ("DECRQSS SGR", "\(esc)P$qm\(st)"),
        ("DECRQSS DECSTBM", "\(esc)P$qr\(st)"),
        ("DECRQSS DECSCUSR", "\(esc)P$q q\(st)"),
        ("XTGETTCAP TN", "\(esc)P+q544e\(st)"),
        ("XTGETTCAP colors", "\(esc)P+q636f6c6f7273\(st)"),
        ("kitty graphics query", "\(esc)_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\(st)"),
        ("DECRQCRA", "\(esc)[1;1;1;1;24;80*y"),
        ("DECRQPSR cursor", "\(esc)[1$w"),
        ("XTQMODKEYS", "\(esc)[?4m"),
    ]

    @Test func swiftTermsRepliesToEveryQueryNeverCountAsTyping() {
        #expect(Self.queries.count == 40)
        var absorber = InputAbsorber()
        var claiming: [String] = []
        var answered = 0
        for query in Self.queries {
            let recorder = Recorder()
            let terminal = Terminal(delegate: recorder, options: TerminalOptions(cols: 80, rows: 24))
            terminal.feed(text: query.bytes)
            if !recorder.frames.isEmpty { answered += 1 }
            for frame in recorder.frames where Self.isUserInput(absorber.filter(frame)) {
                claiming.append("\(query.name): \(String(decoding: frame, as: UTF8.self).debugDescription)")
            }
        }
        #expect(claiming.isEmpty, "frames that would claim the grid: \(claiming)")
        // Guard against a silent pass: most queries must actually have been answered.
        #expect(answered >= 20, "only \(answered) of 40 queries answered")
    }
}
