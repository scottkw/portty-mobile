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
