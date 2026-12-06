import Testing
@testable import PorttyKit

/// The Mac's barAvailability cases (frontend/src/components/__tests__/DesktopControlBar.test.tsx and
/// DesktopControlBar.guest.test.tsx, v2.0.1), ported row for row.
@Suite("DesktopBarAvailabilityTests")
struct DesktopBarAvailabilityTests {
    private static let streaming = DesktopBarState(
        locked: false, reconnecting: false, accessNeeded: false, switching: false, mode: .control, canSurface: true,
        fullscreenAvailable: true, canClipboard: true)

    private static func with(_ change: (inout DesktopBarState) -> Void) -> DesktopBarState {
        var s = streaming
        change(&s)
        return s
    }

    /// The Mac test's view(): hidden, the reason (or "greyed"), or ok.
    private static func view(_ state: DesktopBarState) -> [DesktopBarItem: String] {
        DesktopBarAvailability.availability(state).mapValues { a in
            a.hidden ? "hidden" : a.disabled ? (a.reason ?? "greyed") : "ok"
        }
    }

    private static func all(_ picker: String, _ sendKeys: String, _ clipboard: String, _ swap: String, _ control: String,
                            _ fullscreen: String) -> [DesktopBarItem: String] {
        [.picker: picker, .sendKeys: sendKeys, .clipboard: clipboard, .swap: swap, .control: control,
         .fullscreen: fullscreen]
    }

    @Test(arguments: [
        // streaming: everything enabled
        (streaming, all("ok", "ok", "ok", "ok", "ok", "ok")),
        // locked: what sends is greyed Locked; Swap and Full Screen stay
        (with { $0.locked = true }, all("Locked", "Locked", "Locked", "ok", "Locked", "ok")),
        // reconnecting: the same with Reconnecting
        (with { $0.reconnecting = true }, all("Reconnecting", "Reconnecting", "Reconnecting", "ok", "Reconnecting", "ok")),
        // needs accessibility: Send Keys and the Control segment only
        (with { $0.accessNeeded = true },
         all("ok", "Control needs Accessibility", "ok", "ok", "Control needs Accessibility", "ok")),
        // switching greys the picker only
        (with { $0.switching = true }, all("Switching...", "ok", "ok", "ok", "ok", "ok")),
        // View Only greys Send Keys with Turn on Control first
        (with { $0.mode = .view }, all("ok", "Turn on Control first", "ok", "ok", "ok", "ok")),
        // hides what this viewer can never use
        (with { $0.canSurface = false; $0.fullscreenAvailable = false }, all("hidden", "ok", "ok", "ok", "ok", "hidden")),
        (with { $0.canClipboard = false }, all("ok", "ok", "hidden", "ok", "ok", "ok")),
        // locked wins over View Only
        (with { $0.locked = true; $0.mode = .view }, all("Locked", "Locked", "Locked", "ok", "Locked", "ok")),
        // embedded (the Mac app's Desktop tab) hides Swap only
        (with { $0.embedded = true }, all("ok", "ok", "ok", "hidden", "ok", "ok")),
        // without the control right nothing that drives the Mac is offered
        (with { $0.canControl = false }, all("ok", "hidden", "ok", "hidden", "hidden", "hidden")),
        // a guest with no grants: every item hidden
        (with { $0.guest = true; $0.canControl = false; $0.canSurface = false; $0.canClipboard = false },
         all("hidden", "hidden", "hidden", "hidden", "hidden", "hidden")),
        // a guest never gets the picker, even with the surface right
        (with { $0.guest = true }, all("hidden", "ok", "ok", "ok", "ok", "ok")),
        // guest rows (plan 05-09; the Mac never grants a guest surface): control only
        (with { $0.guest = true; $0.canSurface = false; $0.canClipboard = false },
         all("hidden", "ok", "hidden", "ok", "ok", "ok")),
        // clipboard only: Clipboard, nothing that drives the Mac
        (with { $0.guest = true; $0.canSurface = false; $0.canControl = false; $0.mode = .view },
         all("hidden", "hidden", "ok", "hidden", "hidden", "hidden")),
        // control and clipboard, View Only chosen: Send Keys asks for Control first
        (with { $0.guest = true; $0.canSurface = false; $0.mode = .view },
         all("hidden", "Turn on Control first", "ok", "ok", "ok", "ok")),
    ])
    func availability(state: DesktopBarState, expected: [DesktopBarItem: String]) {
        #expect(Self.view(state) == expected)
    }

    @Test func onlyTheControlSegmentIsMarkedControlOnly() {
        let a = DesktopBarAvailability.availability(Self.with { $0.accessNeeded = true })
        #expect(a[.control]?.controlOnly == true)
        #expect(a[.sendKeys]?.controlOnly == false)
        #expect(DesktopBarAvailability.availability(Self.with { $0.locked = true; $0.accessNeeded = true })[.control]?
            .controlOnly == false)
    }

    /// DesktopControlBar.tsx drops Lock Screen from Send Keys for guests, whatever they were granted.
    @Test func lockScreenIsNeverOfferedToAGuest() {
        #expect(DesktopBarAvailability.offersLockScreen(Self.streaming))
        #expect(!DesktopBarAvailability.offersLockScreen(Self.with { $0.guest = true }))
        #expect(!DesktopBarAvailability.offersLockScreen(Self.with { $0.guest = true; $0.canControl = false }))
    }

    @Test func everyItemHasAnEntry() {
        #expect(Set(DesktopBarAvailability.availability(Self.streaming).keys) == Set(DesktopBarItem.allCases))
    }

    @Test(arguments: [
        ("Main Display", "Main Display"),
        ("Terminal \u{2014} zsh", "Terminal \u{2014} zsh"),
        // control and format characters become one space; runs of spaces collapse; ends are trimmed
        ("  Safari\u{0007}\u{200B}\u{202E}  \tStart\nPage ", "Safari Start Page"),
        ("\u{0000}\u{001B}\u{200D}", ""),
        ("", ""),
    ])
    func cleanName(input: String, expected: String) {
        #expect(DesktopBarAvailability.cleanName(input) == expected)
    }

    @Test func cleanNameKeepsAtMost128Characters() {
        let long = String(repeating: "\u{00E9}", count: 300)
        #expect(DesktopBarAvailability.cleanName(long).count == 128)
        #expect(DesktopBarAvailability.cleanName(String(repeating: "a", count: 128)).count == 128)
    }
}
