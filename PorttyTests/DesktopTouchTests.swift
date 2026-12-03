import Foundation
import PorttyKit
import Testing
@testable import Portty

/// The native side of touch on the desktop stage: the blocked-input toasts. Gestures, the input gate and the 10 s
/// throttle run in the page (DesktopViewer touch.test.ts); every inputBlocked event the page sends shows its toast.
@MainActor
@Suite("DesktopTouchTests")
struct DesktopTouchTests {
    private static func model() throws -> DesktopSessionModel {
        let backend = ScriptedMacBackend(script: MacScript(
            probe: MacProbe(sessions: [], desktopAlways: true), sessionCaps: [:], desktopCap: "SCRIPTED-DESKTOP-CAP-70c4",
            terminal: [], desktop: [], desktopOpenFailures: []))
        let model = DesktopSessionModel(host: try MacHost("mac.example.invalid"), backend: backend)
        model.post = { _ in }
        return model
    }

    private static func event(_ e: String, _ d: String) -> String { #"{"v":1,"t":"event","e":"\#(e)","d":\#(d)}"# }
    private static func blocked(_ reason: String) -> String { event("inputBlocked", #"{"reason":"\#(reason)"}"#) }

    @Test func viewOnlyAndLockedBlockedInputShowTheirToasts() async throws {
        let model = try Self.model()
        _ = await model.handle(Self.blocked("viewOnly"))
        #expect(model.toast?.text == "View Only. Switch to Control in Desktop Options to click and type.")

        _ = await model.handle(Self.blocked("locked"))
        #expect(model.toast?.text
            == "Clicks and typing are off while this Mac is locked. Use Unlock This Mac to enter the password.")
        #expect(model.toast?.seconds == 5)
    }

    /// The page's throttle decides when a toast shows; native shows each one it is sent, and each restarts its timer.
    @Test func eachBlockedEventTheThrottleLetsThroughShowsAgain() async throws {
        let model = try Self.model()
        _ = await model.handle(Self.blocked("locked"))
        let first = try #require(model.toast)
        model.clearToast(first.id)
        #expect(model.toast == nil)
        // The page's next one (10 s later, or a new lock) shows again with a fresh id.
        _ = await model.handle(Self.blocked("locked"))
        let second = try #require(model.toast)
        #expect(second.text == first.text)
        #expect(second.id != first.id)
    }

    @Test func anUnknownReasonShowsNothing() async throws {
        let model = try Self.model()
        _ = await model.handle(Self.blocked("someday"))
        #expect(model.toast == nil)
    }
}
