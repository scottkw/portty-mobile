import UIKit

/// Secondary click and trackpad pinch over the desktop stage (CONTEXT D-16, RESEARCH Q2). WebKit shows its own menu on a
/// secondary click and gives the page no trackpad pinch, so these two come from native recognizers on the viewer's view;
/// the page drops WebKit's own button 2 so a right click goes once. Both recognizers take indirect pointer input only, so
/// fingers stay with the page, never cancel the page's touches, and recognize alongside WebKit's own recognizers.
@MainActor
final class DesktopPointerLayer: NSObject, UIGestureRecognizerDelegate {
    let secondaryTap = UITapGestureRecognizer()
    let pinch = UIPinchGestureRecognizer()
    private weak var model: DesktopSessionModel?

    init(view: UIView, model: DesktopSessionModel) {
        self.model = model
        super.init()
        secondaryTap.buttonMaskRequired = .secondary
        secondaryTap.addTarget(self, action: #selector(onSecondaryTap(_:)))
        pinch.addTarget(self, action: #selector(onPinch(_:)))
        for recognizer in [secondaryTap, pinch] as [UIGestureRecognizer] {
            recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
            recognizer.cancelsTouchesInView = false
            recognizer.delegate = self
            view.addGestureRecognizer(recognizer)
        }
    }

    @objc private func onSecondaryTap(_ recognizer: UITapGestureRecognizer) {
        secondaryTapped(state: recognizer.state, at: recognizer.location(in: recognizer.view))
    }

    @objc private func onPinch(_ recognizer: UIPinchGestureRecognizer) {
        pinched(state: recognizer.state, scale: recognizer.scale, at: recognizer.location(in: recognizer.view))
    }

    /// The view's points are the page's stage pixels (the web view fills the stage at scale 1).
    func secondaryTapped(state: UIGestureRecognizer.State, at point: CGPoint) {
        guard state == .ended else { return }
        model?.secondaryClick(at: point)
    }

    /// A trackpad pinch: `scale` relative to its start, anchored at the pointer.
    func pinched(state: UIGestureRecognizer.State, scale: CGFloat, at point: CGPoint) {
        let phase: DesktopSessionModel.ZoomPhase
        switch state {
        case .began: phase = .began
        case .changed: phase = .changed
        case .ended, .cancelled, .failed: phase = .ended
        default: return
        }
        model?.zoomGesture(phase: phase, scale: scale, at: point)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }

    /// The right click goes on the secondary button's press, read from the event the tap recognizer is offered (the Mac
    /// opens context menus on press too). With the hardware-key responder first responder (plan 04-11) the tap itself
    /// intermittently failed in the Simulator although its secondary-button event arrived, so the tap never runs.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool {
        guard gestureRecognizer === secondaryTap else { return true }
        if event.buttonMask.contains(.secondary),
           let touch = event.allTouches?.first(where: { $0.phase == .began && $0.type == .indirectPointer }) {
            secondaryTapped(state: .ended, at: touch.location(in: gestureRecognizer.view))
        }
        return false
    }
}
