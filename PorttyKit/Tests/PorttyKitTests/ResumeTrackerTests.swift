import Foundation
import Testing
@testable import PorttyKit

// Rules: Mac internal/relay/protocol.go lines 101-118 and 153, hub.go lines 1865-1909,
// scrollback.go lines 29-60 (the ring counts whole output frames, type byte included) and the
// reference client frontend/src/lib/relayClient.ts lines 442-445 and 556-575.

@Suite("ResumeTrackerTests")
struct ResumeTrackerTests {
    private func out(_ n: Int) -> ServerFrame { .output(Data(repeating: 0x61, count: n)) }

    @Test func startsInvalidWithNoQuery() {
        let t = ResumeTracker()
        #expect(!t.isValid)
        #expect(t.offset == 0)
        #expect(t.resumeQuery == nil)
    }

    @Test func replayChunksAreNotCountedAndOffsetMetaSetsTheBase() {
        var t = ResumeTracker()
        #expect(t.apply(.meta(MetaPayload(replay: .full)), hasRendered: false) == .none)
        #expect(t.apply(out(40), hasRendered: false) == .none)
        #expect(!t.isValid)
        #expect(t.resumeQuery == nil)
        #expect(t.apply(.meta(MetaPayload(offset: 100)), hasRendered: false) == .replayComplete)
        #expect(t.isValid)
        #expect(t.offset == 100)
        #expect(t.apply(out(9), hasRendered: true) == .none)
        #expect(t.offset == 110)
        #expect(t.resumeQuery == "resume=110")
    }

    @Test func emptyOutputFrameStillCountsTheTypeByte() {
        var t = ResumeTracker()
        _ = t.apply(.meta(MetaPayload(offset: 5)), hasRendered: false)
        _ = t.apply(.output(Data()), hasRendered: true)
        #expect(t.offset == 6)
    }

    @Test func otherFramesLeaveTheOffsetUnchanged() {
        var t = ResumeTracker()
        _ = t.apply(.meta(MetaPayload(offset: 50)), hasRendered: false)
        let others: [ServerFrame] = [
            .pong, .title("x"), .preview(Data([1, 2, 3])), .grid(cols: 80, rows: 24),
            .unknown(type: 0x7F, payload: Data([9])), .meta(MetaPayload(viewerCount: 3)),
            .meta(MetaPayload(pathClick: true, notice: "path-too-large")),
        ]
        for f in others { #expect(t.apply(f, hasRendered: true) == .none) }
        #expect(t.offset == 50)
        #expect(t.isValid)
    }

    @Test func fullReplayAfterRenderingResetsAndInvalidates() {
        var t = ResumeTracker()
        _ = t.apply(.meta(MetaPayload(offset: 10)), hasRendered: false)
        #expect(t.apply(.meta(MetaPayload(replay: .full)), hasRendered: true) == .resetEmulator)
        #expect(!t.isValid)
        #expect(t.resumeQuery == nil)
    }

    @Test func deltaReplayInvalidatesWithoutReset() {
        var t = ResumeTracker()
        _ = t.apply(.meta(MetaPayload(offset: 10)), hasRendered: false)
        #expect(t.apply(.meta(MetaPayload(replay: .delta)), hasRendered: true) == .none)
        #expect(!t.isValid)
    }

    @Test func invalidateClearsTheQuery() {
        var t = ResumeTracker()
        _ = t.apply(.meta(MetaPayload(offset: 10)), hasRendered: false)
        t.invalidate()
        #expect(!t.isValid)
        #expect(t.resumeQuery == nil)
    }

    @Test func counterOverflowInvalidatesInsteadOfTrapping() {
        var t = ResumeTracker()
        _ = t.apply(.meta(MetaPayload(offset: .max)), hasRendered: false)
        #expect(t.apply(out(1), hasRendered: true) == .none)
        #expect(!t.isValid)
        #expect(t.resumeQuery == nil)
    }

    // Reference client vectors: frontend/src/lib/relayClient.test.ts at v2.0.0 (see Task 2 tests for
    // the exact line ranges); repeated here as table tests of the arithmetic.
    @Test func referenceVectorOffsetThenOutput() {
        var t = ResumeTracker()
        _ = t.apply(.meta(MetaPayload(replay: .full)), hasRendered: false)
        _ = t.apply(.meta(MetaPayload(offset: 10)), hasRendered: false)
        _ = t.apply(.output(Data("xy".utf8)), hasRendered: true)
        #expect(t.resumeQuery == "resume=13")
    }
}

// MARK: Mac tag artifacts (mac-v2.0.0, and the byte-identical mac-v2.0.1 copies)

private struct ReplayCase: Decodable {
    let name: String?
    let replay: String
    let live: String?
}

private struct ReplayMetaFixture: Decodable {
    struct Frames: Decodable { let replayMetaHex: String }
    let frames: Frames
}

private struct PreviewFramesFixture: Decodable {
    struct Case: Decodable { let frame: String }
    let cases: [Case]
}

private let replayChunk = 16 << 10

extension ResumeTrackerTests {
    /// Every replay case of the four fixtures: ris-replay.json and charset-link-replay.json hold arrays,
    /// wrapped-replay.json and softwrap-replay.json one object each. `live` is absent in softwrap-replay.
    private func replayCases(_ tag: String) throws -> [(label: String, value: ReplayCase)] {
        var cases: [(String, ReplayCase)] = []
        for file in ["ris-replay.json", "charset-link-replay.json"] {
            let list = try Fixtures.decode([ReplayCase].self, tag, file)
            for (i, c) in list.enumerated() { cases.append(("\(file)[\(i)] \(c.name ?? "")", c)) }
        }
        for file in ["wrapped-replay.json", "softwrap-replay.json"] {
            cases.append((file, try Fixtures.decode(ReplayCase.self, tag, file)))
        }
        return cases
    }

    /// The frames a v2.0.0 Mac writes after the grid frame for a replay: hub.go Replay.Frames (lines 1828-1852)
    /// is the replay meta, MakeOutputFrame chunks of at most ReplayChunk payload bytes (protocol.go line 135),
    /// then the offset meta whose value is the ring end in frame bytes (scrollback.go lines 29-60).
    private func replayFrames(_ replay: Data, metaFrame: Data) -> (frames: [Data], end: UInt64) {
        var frames = [metaFrame]
        var end: UInt64 = 0
        var start = replay.startIndex
        while start < replay.endIndex {
            let stop = replay.index(start, offsetBy: replayChunk, limitedBy: replay.endIndex) ?? replay.endIndex
            let frame = Data([0x01]) + replay[start..<stop]
            end += UInt64(frame.count)
            frames.append(frame)
            start = stop
        }
        frames.append(Data([0x20]) + Data(#"{"offset":\#(end)}"#.utf8))
        return (frames, end)
    }

    @Test(arguments: Fixtures.tags)
    func replayFixturesDecodeAndLandOnTheOffsetMeta(tag: String) throws {
        let metaHex = try Fixtures.decode(ReplayMetaFixture.self, tag, "path-click.json").frames.replayMetaHex
        let metaFrame = try Fixtures.hex(metaHex)
        let previews = try Fixtures.decode(PreviewFramesFixture.self, tag, "preview-frames.json").cases
            .map { try ServerFrame.decode(Fixtures.base64($0.frame)) }
        let cases = try replayCases(tag)
        #expect(cases.count == 4 + 7 + 1 + 1)

        for (label, c) in cases {
            let replay = try Fixtures.base64(c.replay)
            let (frames, end) = replayFrames(replay, metaFrame: metaFrame)
            let decoded = try frames.map(ServerFrame.decode)

            var received = Data()
            var outputFrames = 0
            var tracker = ResumeTracker()
            for (i, frame) in decoded.enumerated() {
                let isOffsetMeta = i == decoded.count - 1
                let effect = tracker.apply(frame, hasRendered: false)
                if case .output(let payload) = frame {
                    received.append(payload)
                    outputFrames += 1
                    #expect(payload.count <= replayChunk, "\(label)")
                }
                if isOffsetMeta {
                    #expect(effect == .replayComplete, "\(label)")
                    #expect(tracker.isValid && tracker.offset == end, "\(label)")
                } else {
                    #expect(effect == .none, "\(label)")
                    #expect(!tracker.isValid, "\(label)")
                    #expect(tracker.resumeQuery == nil, "\(label)")
                }
            }
            #expect(received == replay, "\(label)")
            if label == "wrapped-replay.json" {
                #expect(replay.count == 76493 && outputFrames == 5, "\(label)")
            }

            var expected = end
            if let live = c.live {
                let liveBytes = try Fixtures.base64(live)
                _ = tracker.apply(try ServerFrame.decode(Data([0x01]) + liveBytes), hasRendered: true)
                expected = end + UInt64(liveBytes.count) + 1
                #expect(tracker.offset == expected, "\(label)")
                #expect(tracker.resumeQuery == "resume=\(expected)", "\(label)")
            }
            for preview in previews { _ = tracker.apply(preview, hasRendered: true) }
            #expect(tracker.offset == expected, "\(label)")
        }
    }

    // frontend/src/lib/relayClient.test.ts at v2.0.0 lines 864-873 and 1207-1226.
    @Test func referenceClientDeltaAnswer() {
        var t = ResumeTracker()
        #expect(t.apply(.meta(MetaPayload(replay: .delta)), hasRendered: true) == .none)
        #expect(t.resumeQuery == nil)
        #expect(t.apply(.meta(MetaPayload(offset: 50)), hasRendered: true) == .replayComplete)
        #expect(t.offset == 50)
        #expect(t.apply(.output(Data("abc".utf8)), hasRendered: true) == .none)
        #expect(t.offset == 54)
    }

    @Test func referenceClientFullAnswerResetsOnce() {
        var t = ResumeTracker()
        var resets = 0
        let frames: [ServerFrame] = [
            .meta(MetaPayload(replay: .full)), .output(Data("everything".utf8)), .meta(MetaPayload(offset: 60)),
        ]
        for f in frames where t.apply(f, hasRendered: true) == .resetEmulator { resets += 1 }
        #expect(resets == 1)
        #expect(t.offset == 60)
        #expect(t.isValid)
    }
}
