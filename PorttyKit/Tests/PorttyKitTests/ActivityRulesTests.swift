import Foundation
import Testing
@testable import PorttyKit

@Suite("ActivityRulesTests")
struct ActivityRulesTests {
    private static func classify(_ text: String) -> OSC9Payload { OSC9Payload.classify(Array(text.utf8)) }

    @Test(arguments: [
        ("4;1;40", OSC9Payload.progress(.set, percent: 40)),
        ("4;3", .progress(.indeterminate, percent: nil)),
        ("4;1;250", .progress(.set, percent: 100)),
        ("4;1", .progress(.set, percent: 0)),
        ("4;0", .progress(.remove, percent: nil)),
        ("4;0;50", .progress(.remove, percent: nil)),
        ("4;2;50", .progress(.error, percent: 50)),
        ("4;4", .progress(.pause, percent: nil)),
        ("4;9", .ignored),
        ("4;1;x", .ignored),
        ("2;foo", .ignored),
        ("1;x", .ignored),
        ("12;x", .ignored),
        ("Build finished", .text("Build finished")),
        ("123;x", .text("123;x")),
    ])
    func classify(input: String, expected: OSC9Payload) {
        #expect(Self.classify(input) == expected)
    }

    @Test func sanitizeRemovesControlAndFormatCharacters() {
        let raw = "a\u{07}b\u{1B}c\u{7F}d\u{85}e\u{202E}f\u{200B}g\u{2066}h\n\ti"
        #expect(ActivityText.sanitize(raw) == "abcdefghi")
        #expect(ActivityText.sanitize("  done  ") == "done")
    }

    @Test func sanitizeCapsAt140Characters() {
        let long = String(repeating: "x", count: 500)
        let capped = ActivityText.sanitize(long)
        #expect(capped.count == 140)
        #expect(capped.hasSuffix("..."))
        let exact = String(repeating: "y", count: 140)
        #expect(ActivityText.sanitize(exact) == exact)
    }

    @Test func progressBannersOnlyOnStateChanges() {
        let steps: [(ProgressState, Int?, ActivityKind?)] = [
            (.set, 10, .progressStarted), (.set, 20, nil), (.set, 30, nil),
            (.set, 100, .progressComplete), (.set, 100, nil), (.remove, nil, nil),
            (.indeterminate, nil, .progressStarted), (.error, 50, .progressError(percent: 50)), (.error, 60, nil),
            (.pause, nil, .progressPaused(percent: nil)), (.set, 70, nil), (.pause, 70, .progressPaused(percent: 70)),
            (.remove, nil, nil), (.set, 5, .progressStarted),
        ]
        var rule = ProgressBannerRule()
        for (index, (state, percent, expected)) in steps.enumerated() {
            let kind = rule.next(state, percent: percent)
            #expect(kind == expected, "step \(index)")
        }
    }

    @Test func bellsCoalescePerSessionFor5Seconds() {
        let t0 = ContinuousClock.now
        let steps: [(String, Double, Bool)] = [("a", 0, true), ("a", 1, false), ("a", 4.9, false), ("b", 2, true), ("a", 5, true), ("b", 6, false)]
        var bells = BellCoalescer<String>()
        for (key, seconds, expected) in steps {
            let posted = bells.shouldPost(key, at: t0.advanced(by: .seconds(seconds)))
            #expect(posted == expected, "\(key) at \(seconds) s")
        }
    }
}
