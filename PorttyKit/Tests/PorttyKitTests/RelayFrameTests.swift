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
