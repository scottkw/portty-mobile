import SwiftUI
import UIKit

/// Shown while the app is locked (UI-SPEC Lock and privacy covers). Opaque system background, never a blur, so a
/// snapshot can never show shapes of the content.
struct LockCover: View {
    let lock: LockCoordinator

    var body: some View {
        // Scrolls only when the largest text sizes overflow (iPhone landscape), so nothing is truncated (plan 04-13).
        GeometryReader { proxy in
            ScrollView {
                content
                    .padding(16)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(uiColor: .systemBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lock.cover")
    }

    private var content: some View {
        VStack(spacing: 0) {
            Image(systemName: "lock.fill")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
                .padding(.bottom, 16)
            Text("Portty is locked")
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(lock.state == .locked(failed: true)
                 ? "Couldn't unlock Portty. Try again."
                 : "Unlock with \(lock.availability.noun) to see your sessions.")
                .font(.body)
                .multilineTextAlignment(.center)
                .padding(.top, 8)
            Button("Unlock Portty") { lock.unlockTapped() }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("lock.unlock")
                .padding(.top, 24)
        }
    }
}

/// Shown when a scene leaves `.active` with the lock on: `lock.fill` only, no text (Phase 3 cover look).
struct PrivacyCover: View {
    var body: some View {
        Image(systemName: "lock.fill")
            .font(.system(size: 44))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemBackground))
            .accessibilityIdentifier("privacy.cover")
    }
}

/// Puts the scene's cover in its own window above alerts, so it hides sheets, alerts and the sidebar too. A window,
/// not a SwiftUI overlay: an overlay sits under a presented sheet (RESEARCH A11). It sits as an invisible background
/// view in WorkspaceRoot so it knows its own window and scene.
struct LockCoverHost: UIViewRepresentable {
    let kind: LockCoordinator.CoverKind?

    func makeCoordinator() -> CoverWindow { CoverWindow() }

    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.isUserInteractionEnabled = false
        view.cover = context.coordinator
        return view
    }

    func updateUIView(_ view: HostView, context: Context) {
        view.kind = kind
        view.apply()
    }

    static func dismantleUIView(_ view: HostView, coordinator: CoverWindow) {
        coordinator.show(nil, over: nil, animated: false)
    }

    final class HostView: UIView {
        var kind: LockCoordinator.CoverKind?
        weak var cover: CoverWindow?

        // At cold launch the first update runs before the view has a window.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        func apply() {
            cover?.show(kind, over: window, animated: true)
        }
    }

    @MainActor
    final class CoverWindow {
        private var window: UIWindow?
        private var shown: LockCoordinator.CoverKind?
        private weak var host: UIWindow?
        /// The text input whose soft keyboard the cover put away, so it comes back on lift (F1: the keyboard sits in
        /// the system's own window above every app window and stayed over the app-switcher card).
        private weak var keyboardOwner: UIResponder?

        /// Shows at once (never animated, so a snapshot cannot catch content); lifts with a 200 ms fade, instant
        /// under Reduce Motion.
        func show(_ kind: LockCoordinator.CoverKind?, over host: UIWindow?, animated: Bool) {
            if let host { self.host = host }
            guard let kind else { return lift(animated: animated) }
            guard let scene = self.host?.windowScene else { return }
            if window?.windowScene !== scene {
                window?.isHidden = true
                let window = UIWindow(windowScene: scene)
                window.windowLevel = .alert + 2  // above DesktopPrivacyCover (.alert + 1)
                self.window = window
                shown = nil
            }
            guard let window else { return }
            if shown == nil { parkKeyboard() }
            if shown != kind {
                let root: UIViewController = switch kind {
                case .lock: UIHostingController(rootView: LockCover(lock: .shared))
                case .privacy: UIHostingController(rootView: PrivacyCover())
                }
                root.view.backgroundColor = .systemBackground  // opaque before SwiftUI draws
                root.view.accessibilityViewIsModal = true
                window.rootViewController = root
                shown = kind
            }
            window.layer.removeAllAnimations()
            window.alpha = 1
            window.isHidden = false
            // Hardware keys go to the cover, never to a terminal behind it.
            if kind == .lock, !window.isKeyWindow { window.makeKey() }
        }

        private func lift(animated: Bool) {
            guard let window, shown != nil else { return }
            shown = nil
            if window.isKeyWindow { host?.makeKey() }
            restoreKeyboard()
            let hide = { [weak self] in
                guard self?.shown == nil else { return }  // shown again during the fade
                window.isHidden = true
                window.rootViewController = nil
            }
            guard animated, !UIAccessibility.isReduceMotionEnabled else { return hide() }
            UIView.animate(withDuration: 0.2, animations: { window.alpha = 0 }, completion: { _ in hide() })
        }

        /// Puts away the soft keyboard of a text input in this cover's window; one in another window is left alone.
        private func parkKeyboard() {
            // Searched in the host window, not through the key window: an inactive scene's window may not be key.
            guard let host, let responder = Self.firstResponder(in: host), responder is UIKeyInput else { return }
            keyboardOwner = responder
            // The desktop's hidden input is shown and hidden only through show(_:) (plan 04-12).
            if let input = responder as? DesktopKeyInput { input.show(false) } else { _ = responder.resignFirstResponder() }
        }

        private static func firstResponder(in view: UIView) -> UIView? {
            if view.isFirstResponder { return view }
            return view.subviews.lazy.compactMap { firstResponder(in: $0) }.first
        }

        /// Brings the keyboard back only if the cover put it away and its view is still in a window.
        private func restoreKeyboard() {
            guard let owner = keyboardOwner else { return }
            keyboardOwner = nil
            guard (owner as? UIView)?.window != nil else { return }
            if let input = owner as? DesktopKeyInput { input.show(true) } else { _ = owner.becomeFirstResponder() }
        }
    }
}
