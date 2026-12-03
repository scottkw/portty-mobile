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

    private static func zoom(_ scale: Double, fit: Bool = false) -> String {
        event("zoom", #"{"scale":\#(scale),"fit":\#(fit)}"#)
    }

    /// The HUD shows the scale to one decimal while pinching and "Fit" after a fit; each zoom event restarts its 1 s.
    @Test func zoomEventsDriveTheHUD() async throws {
        let model = try Self.model()
        #expect(model.zoomHUD == nil)
        _ = await model.handle(Self.zoom(2.46))
        let pinching = try #require(model.zoomHUD)
        #expect(pinching.text == "2.5×")
        #expect(model.zoomScale == 2.46)
        _ = await model.handle(Self.zoom(1, fit: true))
        let fitted = try #require(model.zoomHUD)
        #expect(fitted.text == "Fit")
        #expect(fitted.id != pinching.id)
        #expect(DesktopSessionModel.zoomHUDSeconds == 1)
        // A stale timer (the earlier event's) does not hide the newer HUD.
        model.clearZoomHUD(pinching.id)
        #expect(model.zoomHUD == fitted)
        model.clearZoomHUD(fitted.id)
        #expect(model.zoomHUD == nil)
    }

    @Test func fitToScreenSendsFitAndItsSubtitleShowsTheZoom() async throws {
        var posted: [String] = []
        let model = try Self.model()
        model.post = { posted.append($0) }
        #expect(DesktopToolbar.fitSubtitle(model.zoomScale) == "Zoom 1×")
        _ = await model.handle(Self.zoom(2.5))
        #expect(DesktopToolbar.fitSubtitle(model.zoomScale) == "Zoom 2.5×")
        model.fitToScreen()
        let last = try #require(posted.last)
        let fields = try #require(try JSONSerialization.jsonObject(with: Data(last.utf8)) as? [String: Any])
        #expect(fields["t"] as? String == "cmd")
        #expect(fields["c"] as? String == "fit")
    }

    /// A reloaded page (content process crash) starts at Fit again.
    @Test func aReloadedPageIsAtFit() async throws {
        let model = try Self.model()
        _ = await model.handle(Self.zoom(3))
        model.contentProcessTerminated()
        #expect(model.zoomScale == 1)
    }
}
