import Foundation
import Testing

@testable import PorttyKit

// Desktop signalling (internal/desktop/manager.go at tags v2.0.0 and v2.0.1) against the vendored
// signal-v1.jsonl and signal-guest-v1.jsonl, plus the hand-written lines for the types they lack.
// Fixture line format: {"name","dir","valid","wire"}; a wire object with a "close" key is a WebSocket
// close (DesktopClose), anything else carries a "type" (SignalMessage).

private struct FixtureLine {
    let name: String
    let valid: Bool
    let wire: Data
}

private struct BadFixture: Error { let detail: String }

private func lines(_ tag: String, _ file: String) throws -> [FixtureLine] {
    let text = String(decoding: try Fixtures.data(tag, file), as: UTF8.self)
    return try text.split(separator: "\n").map { raw in
        guard let obj = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
            let name = obj["name"] as? String, let valid = obj["valid"] as? Bool,
            let wire = obj["wire"] as? [String: Any]
        else { throw BadFixture(detail: String(raw)) }
        return FixtureLine(name: name, valid: valid, wire: try JSONSerialization.data(withJSONObject: wire))
    }
}

/// Canonical text of a JSON object (sorted keys), so true and 1 stay distinct and key order is ignored.
private func canonical(_ data: Data) throws -> String {
    let obj = try JSONSerialization.jsonObject(with: data)
    return String(decoding: try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]), as: UTF8.self)
}

private func hasClose(_ wire: Data) throws -> Bool {
    let obj = try JSONSerialization.jsonObject(with: wire) as? [String: Any]
    return obj?["close"] != nil
}

private func expectedClose(_ code: Int) -> DesktopClose? {
    switch code {
    case 4430: .denied
    case 4431: .admitTimeout
    case 4432: .revoked
    case 4433: .shareEnded
    case 4434: .replaced
    case 4429: .full
    case 4410: .desktopOff
    case 4401: .tokenRejected
    default: nil
    }
}

private let signalFiles = ["signal-v1.jsonl", "signal-guest-v1.jsonl"]

@Suite("SignalFixtureTests")
struct SignalFixtureTests {
    /// Decodes every line of `file` in `tag`; returns the decoded values (messages, or closes as nil).
    func checkFile(_ tag: String, _ file: String) throws -> [SignalMessage?] {
        let all = try lines(tag, file)
        #expect(!all.isEmpty)
        var decoded: [SignalMessage?] = []
        for line in all {
            let text = String(decoding: line.wire, as: UTF8.self)
            if try hasClose(line.wire) {
                let obj = try #require(try JSONSerialization.jsonObject(with: line.wire) as? [String: Any])
                let code = try #require(obj["close"] as? Int)
                let reason = try #require(obj["reason"] as? String)
                #expect(DesktopClose(code: code, reason: reason) == expectedClose(code), "\(line.name)")
                decoded.append(nil)
                continue
            }
            if !line.valid {
                #expect(throws: (any Error).self, "\(line.name)") { try SignalMessage.decode(text: text) }
                decoded.append(nil)
                continue
            }
            let message = try SignalMessage.decode(text: text)
            if case .unknown = message { Issue.record("\(line.name) decoded as unknown") }
            #expect(try canonical(Data(try message.encodedText().utf8)) == canonical(line.wire), "\(line.name)")
            decoded.append(message)
        }
        return decoded
    }

    // Hand-written from manager.go at v2.0.1 lines 113-154 (msgHello .. msgError), not recorded; see Fixtures/README.md.
    @Test func handwrittenLinesDecodeToTheirCaseAndRoundTrip() throws {
        let all = try lines("mac-v2.0.1", "handwritten-signal.jsonl")
        #expect(all.map(\.name) == ["offer", "answer", "ping", "pong", "size", "error-version"])
        let decoded = try checkFile("mac-v2.0.1", "handwritten-signal.jsonl")
        #expect(
            decoded == [
                .offer(.init(sdp: "v=0\r\ns=-\r\n")), .answer(.init(sdp: "v=0\r\ns=-\r\n")),
                .ping(.init(n: 7)), .pong(.init(n: 7)), .size(.init(w: 1470, h: 956)),
                .error(.init(code: "version")),
            ])
    }

    @Test func offerWithoutSDPThrows() {
        #expect(throws: (any Error).self) { try SignalMessage.decode(text: #"{"type":"offer"}"#) }
    }

    @Test(arguments: Fixtures.tags, signalFiles)
    func everyFixtureLineDecodesAndRoundTrips(tag: String, file: String) throws {
        _ = try checkFile(tag, file)
    }

    @Test(arguments: signalFiles)
    func tagsDecodeToEqualValues(file: String) throws {
        let old = try checkFile("mac-v2.0.0", file)
        let new = try checkFile("mac-v2.0.1", file)
        #expect(old == new)
    }

    @Test func unknownTypeIsKept() throws {
        #expect(try SignalMessage.decode(text: #"{"type":"brand_new","x":1}"#) == .unknown(type: "brand_new"))
    }

    @Test(arguments: [
        #"{"type":"select","kind":"display"}"#,  // missing id
        #"{"type":"select","kind":"display","id":"0"}"#,  // mistyped id
        #"{"type":"hello","caps":{}}"#,  // missing v
        #"{"type":"quality","slow":"yes"}"#,
        #"{"type":"size","w":1}"#,
        #"{"x":1}"#,  // no type
        #"{"type":5}"#,
        "[1]",
        "not json",
        "",
    ])
    func malformedThrows(text: String) {
        #expect(throws: (any Error).self) { try SignalMessage.decode(text: text) }
    }

    private func serverHello(tag: String = "mac-v2.0.0") throws -> Hello {
        let first = try #require(try lines(tag, "signal-v1.jsonl").first { $0.name == "hello-server" })
        guard case .hello(let hello) = try SignalMessage.decode(text: String(decoding: first.wire, as: UTF8.self))
        else { throw BadFixture(detail: "hello-server is not a hello") }
        return hello
    }

    @Test(arguments: Fixtures.tags)
    func serverHelloValidates(tag: String) throws {
        let hello = try serverHello(tag: tag)
        #expect(try hello.validatedServerHello() == hello)
    }

    @Test func helloVersionMismatchThrows() throws {
        var hello = try serverHello()
        hello.v = 2
        #expect(throws: Hello.ValidationError.versionMismatch(2)) { try hello.validatedServerHello() }
    }

    @Test(arguments: ["XYZ", "0123456789ABCDEF", "0123456789abcde", "0123456789abcdef0", "0123456789abcdeg", ""])
    func helloBadViewerThrows(viewer: String) throws {
        var hello = try serverHello()
        hello.viewer = viewer
        #expect(throws: Hello.ValidationError.badViewerID(viewer)) { try hello.validatedServerHello() }
    }

    @Test func helloWithoutViewerThrows() throws {
        var hello = try serverHello()
        hello.viewer = nil
        #expect(throws: Hello.ValidationError.badViewerID(nil)) { try hello.validatedServerHello() }
    }

    @Test(arguments: [
        (4430, "denied", DesktopClose.denied), (4431, "admit_timeout", .admitTimeout),
        (4432, "revoked", .revoked), (4433, "share_ended", .shareEnded), (4434, "replaced", .replaced),
        (4429, "full", .full), (4410, "off", .desktopOff), (4401, "token_invalid", .tokenRejected),
        (1002, "version", .protocolVersion),
        (1002, "bad_message", .other(code: 1002, reason: "bad_message")),
        (4999, "x", .other(code: 4999, reason: "x")),
    ])
    func closeCodes(code: Int, reason: String, expected: DesktopClose) {
        #expect(DesktopClose(code: code, reason: reason) == expected)
    }
}
