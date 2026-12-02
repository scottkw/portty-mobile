import Foundation

/// Whether a Mac's section shows the Desktop row (DISC-06, CONTEXT D-10, D-11).
public enum DesktopRowRule {
    /// `resolvedState` is nil while the Mac is being checked, so a cached state never shows the row. `desktopAlways`
    /// comes only from a 200 probe: the host directory clears it on every other outcome, because a refused connection
    /// also maps to `.nothingShared` (RESEARCH Pitfall 6). No `default`: a new state must decide here.
    public static func isVisible(resolvedState: HostState?, desktopAlways: Bool) -> Bool {
        guard let resolvedState, desktopAlways else { return false }
        switch resolvedState {
        case .ready, .nothingShared:
            return true
        case .notRunningPortty, .otherAccount, .tailscaleOff, .unreachable:
            return false
        }
    }
}
