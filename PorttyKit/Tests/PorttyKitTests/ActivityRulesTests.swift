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
        var rule = ProgressBannerRule()
        #expect(rule.next(.set, percent: 10) == .progressStarted)
        #expect(rule.next(.set, percent: 20) == nil)
        #expect(rule.next(.set, percent: 30) == nil)
        #expect(rule.next(.set, percent: 100) == .progressComplete)
        #expect(rule.next(.set, percent: 100) == nil)
        #expect(rule.next(.remove, percent: nil) == nil)
        #expect(rule.next(.indeterminate, percent: nil) == .progressStarted)
        #expect(rule.next(.error, percent: 50) == .progressError(percent: 50))
        #expect(rule.next(.error, percent: 60) == nil)
        #expect(rule.next(.pause, percent: nil) == .progressPaused(percent: nil))
        #expect(rule.next(.set, percent: 70) == nil)
        #expect(rule.next(.pause, percent: 70) == .progressPaused(percent: 70))
        #expect(rule.next(.remove, percent: nil) == nil)
        #expect(rule.next(.set, percent: 5) == .progressStarted)
    }

    @Test func bellsCoalescePerSessionFor5Seconds() {
        var bells = BellCoalescer<String>()
        let t0 = ContinuousClock.now
        #expect(bells.shouldPost("a", at: t0))
        #expect(!bells.shouldPost("a", at: t0.advanced(by: .seconds(1))))
        #expect(!bells.shouldPost("a", at: t0.advanced(by: .seconds(4.9))))
        #expect(bells.shouldPost("b", at: t0.advanced(by: .seconds(2))))
        #expect(bells.shouldPost("a", at: t0.advanced(by: .seconds(5))))
        #expect(!bells.shouldPost("b", at: t0.advanced(by: .seconds(6))))
    }
}
