import PorttyKit
import SwiftUI

/// Opens a surface in a new window (CONTEXT D-02, D-04). iPad only: callers check `supportsMultipleWindows`.
@MainActor
struct WindowOpener {
    static let refusedText = "Couldn't open a new window. Close a window, then try again."
    /// Declared in NSUserActivityTypes; carries only the encoded SurfaceRef (CONTEXT D-03).
    static let activityType = "app.portty.mobile.surface"

    let openWindow: OpenWindowAction
    /// The requesting window, which shows the toast if the system refuses.
    let workspace: WorkspaceModel

    /// Windows asked for in this run start on the surface they were opened with: on a phone (the iPhone Duo) too,
    /// where a launch otherwise reopens the last surface (AppRouter.launchSurface), and under `-uitest-reset`.
    static var openedThisRun: Set<UUID> = []

    func open(_ surface: SurfaceRef?) {
        // A fresh nonce every time, so the same surface opens a second viewer instead of focusing the first window.
        let value = WindowValue(id: UUID(), surface: surface)
        Self.openedThisRun.insert(value.id)
        openWindow(value: value)
        // openWindow reports nothing, so a window that never connected counts as refused (CONTEXT D-04: no alert).
        Task { [workspace] in
            try? await Task.sleep(for: .seconds(2))
            if !SceneRegistry.shared.contains(windowID: value.id) {
                workspace.showToast(Self.refusedText, for: .seconds(4))
            }
        }
    }

    /// The drag-out payload: dropped at the screen edge it makes a window that continues this activity.
    static func activity(for surface: SurfaceRef) -> NSUserActivity {
        let activity = NSUserActivity(activityType: activityType)
        activity.userInfo = ["surface": surface.encoded()]
        // Never leaves this device: no Handoff, Spotlight or Siri suggestions.
        activity.isEligibleForHandoff = false
        activity.isEligibleForSearch = false
        activity.isEligibleForPrediction = false
        return activity
    }

    static func itemProvider(for surface: SurfaceRef) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerObject(activity(for: surface), visibility: .all)  // the system reads it to make the new window
        return provider
    }
}
