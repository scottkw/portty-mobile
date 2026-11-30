import Foundation
import Testing
@testable import PorttyKit

// Wire values: Mac internal/relay/protocol.go at v2.0.0 and v2.0.1 (lines 12-31 type bytes,
// 64-70 grid frame, 72-88 resize claim, 99-118 MetaPayload, 141 MaxInputPayload) and
// internal/relay/close_reasons.go (lines 13-31).

@Suite("RelayFrameTests")
struct RelayFrameTests {
    private func meta(_ json: String) -> Data { Data([0x20]) + Data(json.utf8) }

    // MARK: ServerFrame.decode

    @Test func outputFrame() throws {
        #expect(try ServerFrame.decode(Data([0x01, 0x68, 0x69])) == .output(Data("hi".utf8)))
        #expect(try ServerFrame.decode(Data([0x01])) == .output(Data()))
    }

    @Test func gridFrameIsBigEndian() throws {
        #expect(try ServerFrame.decode(Data([0x02, 0x00, 0x50, 0x00, 0x18])) == .grid(cols: 80, rows: 24))
        #expect(try ServerFrame.decode(Data([0x02, 0x01, 0x2C, 0x00, 0x02])) == .grid(cols: 300, rows: 2))
    }

    @Test(arguments: [
        [0x02, 0x00, 0x00, 0x00, 0x18], [0x02, 0x00, 0x50, 0x00, 0x00],
        [0x02, 0xFF, 0xFF, 0xFF, 0xFF], [0x02, 0x03, 0xE9, 0x00, 0x18], [0x02, 0x00, 0x50, 0x03, 0xE9],
    ] as [[UInt8]])
    func gridFrameOutsideSaneBoundsThrows(bytes: [UInt8]) {
        #expect(throws: RelayDecodeError.badGrid) { try ServerFrame.decode(Data(bytes)) }
    }

    @Test func gridFrameAtTheBoundsDecodes() throws {
        #expect(try ServerFrame.decode(Data([0x02, 0x00, 0x01, 0x00, 0x01])) == .grid(cols: 1, rows: 1))
        #expect(try ServerFrame.decode(Data([0x02, 0x03, 0xE8, 0x03, 0xE8])) == .grid(cols: 1000, rows: 1000))
    }

    @Test(arguments: [[0x02], [0x02, 0x00, 0x50], [0x02, 0x00, 0x50, 0x00]] as [[UInt8]])
    func shortGridFrameThrows(bytes: [UInt8]) {
        #expect(throws: RelayDecodeError.truncated(type: 0x02)) { try ServerFrame.decode(Data(bytes)) }
    }

    @Test func titleFrame() throws {
        #expect(try ServerFrame.decode(Data([0x03]) + Data("t".utf8)) == .title("t"))
        #expect(throws: RelayDecodeError.badTitle) { try ServerFrame.decode(Data([0x03, 0xFF, 0xFE])) }
    }

    @Test func pongPreviewUnknownAndEmpty() throws {
        #expect(try ServerFrame.decode(Data([0x04])) == .pong)
        #expect(try ServerFrame.decode(Data([0x21, 0xAA])) == .preview(Data([0xAA])))
        #expect(try ServerFrame.decode(Data([0x7F, 0x01])) == .unknown(type: 0x7F, payload: Data([0x01])))
        #expect(throws: RelayDecodeError.empty) { try ServerFrame.decode(Data()) }
    }

    @Test func decodeIgnoresDataSliceStartIndex() throws {
        let whole = Data([0xEE, 0x01, 0x61, 0x62])
        #expect(try ServerFrame.decode(whole.dropFirst()) == .output(Data("ab".utf8)))
    }

    // MARK: MetaPayload

    @Test func metaReplayAndPathClick() throws {
        let frame = try ServerFrame.decode(meta(#"{"replay":"full","pathClick":true}"#))
        #expect(frame == .meta(MetaPayload(replay: .full, pathClick: true)))
    }

    @Test func metaOffsetIsUInt64() throws {
        #expect(try ServerFrame.decode(meta(#"{"offset":12345}"#)) == .meta(MetaPayload(offset: 12345)))
        #expect(try ServerFrame.decode(meta(#"{"offset":18446744073709551615}"#)) == .meta(MetaPayload(offset: .max)))
    }

    @Test func metaViewerCountAndNotice() throws {
        let frame = try ServerFrame.decode(meta(#"{"viewerCount":2,"notice":"path-unsupported","replay":"delta"}"#))
        #expect(frame == .meta(MetaPayload(viewerCount: 2, replay: .delta, notice: "path-unsupported")))
    }

    @Test func emptyObjectAndUnknownKeys() throws {
        #expect(try ServerFrame.decode(meta("{}")) == .meta(MetaPayload()))
        #expect(try ServerFrame.decode(meta(#"{"future":[1,2],"offset":7}"#)) == .meta(MetaPayload(offset: 7)))
    }

    @Test(arguments: [
        #"{"offset":-1}"#, #"{"offset":1.5}"#, #"{"offset":"9"}"#, #"{"offset":18446744073709551616}"#,
        #"{"replay":"partial"}"#, #"{"viewerCount":"2"}"#, #"{"pathClick":1}"#,
        "not json", "[1]", "",
    ])
    func malformedMetaThrowsBadMeta(json: String) {
        #expect {
            try ServerFrame.decode(meta(json))
        } throws: { error in
            guard case RelayDecodeError.badMeta = error else { return false }
            return true
        }
    }

    // MARK: ClientFrame

    @Test func inputSplitsAtMaxPayload() {
        #expect(ClientFrame.maxInputPayload == 32767)
        let big = Data(repeating: 0x61, count: 32768)
        let frames = ClientFrame.input(big)
        #expect(frames.count == 2)
        #expect(frames[0] == Data([0x10]) + Data(repeating: 0x61, count: 32767))
        #expect(frames[1] == Data([0x10, 0x61]))
        #expect(ClientFrame.input(Data()).isEmpty)
        #expect(ClientFrame.input(Data(repeating: 0, count: 65534)).count == 2)
        #expect(ClientFrame.input(Data(repeating: 0, count: 32767)).count == 1)
        #expect(ClientFrame.input(Data("x".utf8)) == [Data([0x10, 0x78])])
    }

    @Test func inputOfASliceUsesItsContent() {
        let whole = Data([0xEE, 0x61, 0x62])
        #expect(ClientFrame.input(whole.dropFirst()) == [Data([0x10, 0x61, 0x62])])
    }

    @Test func resizeFrames() {
        #expect(ClientFrame.reportResize(cols: 80, rows: 24) == Data([0x11, 0x00, 0x50, 0x00, 0x18]))
        #expect(ClientFrame.claimResize(cols: 80, rows: 24) == Data([0x11, 0x00, 0x50, 0x00, 0x18, 0x01]))
        #expect(ClientFrame.reportResize(cols: 300, rows: 2) == Data([0x11, 0x01, 0x2C, 0x00, 0x02]))
        #expect(ClientFrame.ping == Data([0x12]))
    }

    // MARK: TerminalCloseVerdict

    @Test(arguments: [
        (1000, "share stopped", TerminalCloseVerdict.final(.shareStopped)),
        (1000, "session ended", .final(.sessionEnded)),
        (1000, "", .retry),
        (1000, "detach", .retry),
        (1012, "service restart", .retry),
        (1008, "too slow", .retry),
        (1006, "", .retry),
        (1006, "share stopped", .retry),
    ])
    func closeVerdictTable(code: Int, reason: String, expected: TerminalCloseVerdict) {
        #expect(TerminalCloseVerdict.classify(code: code, reason: reason) == expected)
    }
}

// MARK: Mac tag artifacts (v2.0.0, and the byte-identical v2.0.1 copies)

private struct PathClickFixture: Decodable {
    struct Frames: Decodable {
        let replayMetaHex: String
        let noticeUnsupportedHex: String
        let noticeTooLargeHex: String
    }
    let frames: Frames
}

private struct PreviewFixture: Decodable {
    struct Case: Decodable {
        let name: String
        let frame: String
    }
    let cases: [Case]
}

private struct CloseReasonLiteralError: Error { let name: String; let count: Int }

extension RelayFrameTests {
    // internal/relay/protocol_test.go lines 214-255 (TestPathClickFrames_Fixture) pins these hex frames
    // byte for byte against the Mac's own MakeMeta.
    @Test(arguments: Fixtures.tags)
    func pathClickMetaFramesDecode(tag: String) throws {
        let frames = try Fixtures.decode(PathClickFixture.self, tag, "path-click.json").frames
        #expect(try ServerFrame.decode(Fixtures.hex(frames.replayMetaHex))
            == .meta(MetaPayload(replay: .full, pathClick: true)))
        #expect(try ServerFrame.decode(Fixtures.hex(frames.noticeUnsupportedHex))
            == .meta(MetaPayload(notice: "path-unsupported")))
        #expect(try ServerFrame.decode(Fixtures.hex(frames.noticeTooLargeHex))
            == .meta(MetaPayload(notice: "path-too-large")))
    }

    // frontend/src/lib/__tests__/fixtures/preview-frames.json: seven 0x21 frames (header and chunk cases).
    @Test(arguments: Fixtures.tags)
    func previewFramesDecodeToPreviewPayload(tag: String) throws {
        let cases = try Fixtures.decode(PreviewFixture.self, tag, "preview-frames.json").cases
        #expect(cases.count == 7)
        for c in cases {
            let frame = try Fixtures.base64(c.frame)
            #expect(frame.first == 0x21, "\(c.name)")
            #expect(try ServerFrame.decode(frame) == .preview(Data(frame.dropFirst())), "\(c.name)")
        }
    }

    // internal/relay/close_reasons.go at v2.0.0 lines 13-21 (literals) and 27-31 (IsTerminalClose). The
    // literals are read from the vendored file, so a renamed or duplicated constant fails here, not silently.
    private func closeReasonLiteral(_ name: String, in source: String) throws -> String {
        let pattern = try Regex("(?m)^\\s*\(name)\\s*=\\s*\"([^\"]*)\"")
        let found = source.matches(of: pattern)
        guard found.count == 1, let literal = found[0].output[1].substring else {
            throw CloseReasonLiteralError(name: name, count: found.count)
        }
        return String(literal)
    }

    @Test(arguments: Fixtures.tags)
    func closeReasonLiteralsFromTheMacSourceClassify(tag: String) throws {
        let source = try #require(String(data: Fixtures.data(tag, "close_reasons.go.txt"), encoding: .utf8))
        let shareStopped = try closeReasonLiteral("CloseReasonShareStopped", in: source)
        let sessionEnded = try closeReasonLiteral("CloseReasonSessionEnded", in: source)
        let serviceRestart = try closeReasonLiteral("CloseReasonServiceRestart", in: source)
        #expect(TerminalCloseVerdict.classify(code: 1000, reason: shareStopped) == .final(.shareStopped))
        #expect(TerminalCloseVerdict.classify(code: 1000, reason: sessionEnded) == .final(.sessionEnded))
        #expect(TerminalCloseVerdict.classify(code: 1012, reason: serviceRestart) == .retry)
    }

    @Test func missingOrDuplicateCloseReasonLiteralFailsLoudly() {
        #expect(throws: CloseReasonLiteralError.self) {
            try closeReasonLiteral("CloseReasonShareStopped", in: "const CloseReasonOther = \"x\"")
        }
        #expect(throws: CloseReasonLiteralError.self) {
            try closeReasonLiteral("A", in: "A = \"1\"\nA = \"2\"")
        }
    }

    // frontend/src/lib/__tests__/closeReasons.test.ts lines 12-19 (isTerminalClose vectors) and line 66
    // ("other account" is client-only, never terminal from the wire).
    @Test(arguments: [(1000, "detach"), (1000, "other account"), (1006, "share stopped"), (1008, "too slow")])
    func referenceClientRetryVectors(code: Int, reason: String) {
        #expect(TerminalCloseVerdict.classify(code: code, reason: reason) == .retry)
    }
}
