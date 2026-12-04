import Foundation
import PorttyKit
import Testing
import UIKit
import WebKit
@testable import Portty

/// Plan 04-09: the native pointer layer in front of the desktop stage (secondary click and trackpad pinch, indirect
/// pointer only) and the stage's missing context menu (CONTEXT D-16, RESEARCH Q2).
@MainActor
@Suite("DesktopPointerTests")
struct DesktopPointerTests {
    private static let host = try! MacHost("mac.example.invalid")

    /// A model on a silent backend, and the page commands it posts (name and fields).
    private static func model() -> (DesktopSessionModel, () -> [(String, [String: Any])]) {
        let model = DesktopSessionModel(
            host: host,
            backend: ScriptedMacBackend(script: MacScript(
                probe: MacProbe(sessions: [], desktopAlways: true), sessionCaps: [:], desktopCap: nil, terminal: [],
                desktop: [])))
        var posted: [String] = []
        model.post = { posted.append($0) }
        return (model, {
            posted.compactMap { json in
                guard let fields = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
                      fields["t"] as? String == "cmd", let name = fields["c"] as? String else { return nil }
                return (name, fields)
            }
        })
    }

    private static let indirect = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]

    @Test func recognizersTakeIndirectPointerOnlyAndNeverCancelTouches() {
        let (model, _) = Self.model()
        let view = UIView()
        let layer = DesktopPointerLayer(view: view, model: model)
        #expect(layer.secondaryTap.buttonMaskRequired == .secondary)
        for recognizer in [layer.secondaryTap, layer.pinch] as [UIGestureRecognizer] {
            #expect(recognizer.allowedTouchTypes == Self.indirect)
            #expect(!recognizer.cancelsTouchesInView)
            #expect(view.gestureRecognizers?.contains(recognizer) == true)
            // WebKit's own recognizers keep working beside them.
            #expect(layer.gestureRecognizer(recognizer, shouldRecognizeSimultaneouslyWith: UIPanGestureRecognizer()))
        }
    }

    @Test func secondaryTapSendsSecondaryClickAtItsPoint() throws {
        let (model, commands) = Self.model()
        let layer = DesktopPointerLayer(view: UIView(), model: model)
        layer.secondaryTapped(state: .began, at: CGPoint(x: 1, y: 1))
        layer.secondaryTapped(state: .ended, at: CGPoint(x: 120.5, y: 300))
        let clicks = commands().filter { $0.0 == "secondaryClick" }
        try #require(clicks.count == 1)
        #expect(clicks[0].1["x"] as? Double == 120.5)
        #expect(clicks[0].1["y"] as? Double == 300)
    }

    @Test func pinchPhasesSendZoomGestureWithScaleAndPoint() {
        let (model, commands) = Self.model()
        let layer = DesktopPointerLayer(view: UIView(), model: model)
        layer.pinched(state: .began, scale: 1, at: CGPoint(x: 10, y: 20))
        layer.pinched(state: .changed, scale: 2, at: CGPoint(x: 10, y: 20))
        layer.pinched(state: .ended, scale: 2, at: CGPoint(x: 10, y: 20))
        layer.pinched(state: .cancelled, scale: 2, at: CGPoint(x: 10, y: 20))
        layer.pinched(state: .possible, scale: 2, at: CGPoint(x: 10, y: 20))
        let zooms = commands().filter { $0.0 == "zoomGesture" }.map { $0.1 }
        #expect(zooms.map { $0["phase"] as? String } == ["began", "changed", "ended", "ended"])
        #expect(zooms.map { $0["scale"] as? Double } == [1, 2, 2, 2])
        #expect(zooms.allSatisfy { $0["x"] as? Double == 10 && $0["y"] as? Double == 20 })
    }

    @Test func stageHasNoContextMenu() async {
        let (model, _) = Self.model()
        let host = ViewerWebHost(model: model)
        #expect(host.webView.uiDelegate === host)
        let selector = #selector(WKUIDelegate.webView(_:contextMenuConfigurationForElement:completionHandler:))
        #expect(host.responds(to: selector))
        // The pointer layer sits on the host's view.
        #expect(host.webView.gestureRecognizers?.contains { ($0 as? UITapGestureRecognizer)?.buttonMaskRequired == .secondary } == true)
        host.tearDown()
        #expect(host.webView.uiDelegate == nil)
    }
}
