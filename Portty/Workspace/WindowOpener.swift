import PorttyKit
import SwiftUI

/// Opens a surface in a new window (CONTEXT D-02, D-04). iPad only: callers check `supportsMultipleWindows`.
@MainActor
struct WindowOpener {
    static let refusedText = "Couldn't open a new window. Close a window, then try again."

    let openWindow: OpenWindowAction
    /// The requesting window, which shows the toast if the system refuses.
    let workspace: WorkspaceModel

    #if DEBUG
    /// Windows asked for in this run keep their surface under `-uitest-reset` (only restored windows start clean).
    static var openedThisRun: Set<UUID> = []
    #endif

    func open(_ surface: SurfaceRef?) {
        // A fresh nonce every time, so the same surface opens a second viewer instead of focusing the first window.
        let value = WindowValue(id: UUID(), surface: surface)
        #if DEBUG
        Self.openedThisRun.insert(value.id)
        #endif
        openWindow(value: value)
        // openWindow reports nothing, so a window that never connected counts as refused (CONTEXT D-04: no alert).
        Task { [workspace] in
            try? await Task.sleep(for: .seconds(2))
            if !SceneRegistry.shared.contains(windowID: value.id) {
                workspace.showToast(Self.refusedText, for: .seconds(4))
            }
        }
    }
}
