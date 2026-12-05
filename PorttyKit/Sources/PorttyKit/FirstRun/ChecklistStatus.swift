import Foundation

/// What one Mac in the host list has told the app, in host-list order (CONTEXT D-02: facts only, never guesses).
public struct MacAnswer: Sendable, Equatable {
    public let displayName: String
    public let state: HostState?
    public let isChecking: Bool
    public let sessionCount: Int
    public let desktopAlways: Bool
    public let seenPortty: Bool

    public init(displayName: String, state: HostState?, isChecking: Bool, sessionCount: Int, desktopAlways: Bool,
                seenPortty: Bool) {
        self.displayName = displayName
        self.state = state
        self.isChecking = isChecking
        self.sessionCount = sessionCount
        self.desktopAlways = desktopAlways
        self.seenPortty = seenPortty
    }
}

public enum ChecklistItemStatus: Sendable, Equatable {
    /// `sessions` is set only on row 4 when the Mac shares sessions (nil there means Always-available desktop).
    case done(mac: String?, sessions: Int?)
    case needsAttention(mac: String?)
    case notCheckedYet
    case checking
}

/// The first-run checklist's four rows from plain facts (UI-SPEC "First-run checklist").
public enum ChecklistStatus {
    public static func rows(tailscaleUp: Bool, answers: [MacAnswer]) -> [ChecklistItemStatus] {
        // RESEARCH Q1: row 1 is always known, so it is never Not checked yet or Checking.
        let tailscale: ChecklistItemStatus = tailscaleUp ? .done(mac: nil, sessions: nil) : .needsAttention(mac: nil)
        return [tailscale, .notCheckedYet, .notCheckedYet, .notCheckedYet]
    }
}
