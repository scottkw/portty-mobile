import SwiftUI
import UIKit

/// The app-switcher privacy cover (CONTEXT D-22, UI-SPEC U-07, O-1 default): while the unlock sheet is up and the scene is
/// not active, a window above alerts hides the field and the Mac's screen from the snapshot. A window, not a SwiftUI
/// overlay: an overlay in the screen sits under the presented sheet (RESEARCH A11). Only this cover reacts to .inactive;
/// nothing else is torn down (Pitfall 11). It sits as an invisible background view so it knows its own window scene.
struct DesktopPrivacyCover: UIViewRepresentable {
    let shown: Bool

    /// O-1 default: covered only while the unlock sheet is up, never for the desktop alone.
    static func shows(unlockSheet: Bool, phase: ScenePhase) -> Bool { unlockSheet && phase != .active }

    func makeCoordinator() -> Cover { Cover() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.set(shown, in: view.window?.windowScene)
    }

    static func dismantleUIView(_ view: UIView, coordinator: Cover) {
        coordinator.set(false, in: nil)
    }

    @MainActor
    final class Cover {
        private(set) var window: UIWindow?

        /// Raises the cover on `scene`, or releases it. UIKit, not a hosting controller, so it is drawn before the snapshot.
        func set(_ shown: Bool, in scene: UIWindowScene?) {
            guard shown, let scene else {
                window?.isHidden = true
                window = nil
                return
            }
            guard window?.windowScene !== scene else { return }
            window?.isHidden = true
            let cover = UIViewController()
            cover.view.backgroundColor = .systemBackground
            let lock = UIImageView(image: UIImage(
                systemName: "lock.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 44)))
            lock.tintColor = .secondaryLabel
            lock.translatesAutoresizingMaskIntoConstraints = false
            cover.view.addSubview(lock)
            NSLayoutConstraint.activate([
                lock.centerXAnchor.constraint(equalTo: cover.view.centerXAnchor),
                lock.centerYAnchor.constraint(equalTo: cover.view.centerYAnchor),
            ])
            cover.view.accessibilityElementsHidden = true
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .alert + 1
            window.rootViewController = cover
            window.isHidden = false
            self.window = window
        }
    }
}
