import SwiftUI
import UIKit

/// Hands the window's scene to its WorkspaceModel and keeps the scene title on the open surface, so Stage Manager and
/// the app switcher label every window (UI-SPEC Sidebar and windows). UIKit has no scene subtitle on iOS, so only the
/// title is set; the Mac name shows in the sidebar and the terminal's own title.
struct SceneAccessor: UIViewRepresentable {
    let workspace: WorkspaceModel
    let title: String

    func makeUIView(context: Context) -> SceneView {
        let view = SceneView()
        view.isUserInteractionEnabled = false
        #if DEBUG
        // UI tests read back the scene's real title (XCUITest exposes no window title).
        view.isAccessibilityElement = true
        view.accessibilityLabel = "Window title"
        view.accessibilityIdentifier = "workspace.windowTitle"
        #else
        view.isAccessibilityElement = false
        #endif
        return view
    }

    func updateUIView(_ view: SceneView, context: Context) {
        view.onScene = { [workspace, title, weak view] scene in
            workspace.windowScene = scene
            scene.title = title
            #if DEBUG
            view?.accessibilityValue = scene.title
            #endif
        }
        if let scene = view.window?.windowScene { view.onScene?(scene) }
    }

    final class SceneView: UIView {
        var onScene: ((UIWindowScene) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let scene = window?.windowScene { onScene?(scene) }
        }
    }
}
