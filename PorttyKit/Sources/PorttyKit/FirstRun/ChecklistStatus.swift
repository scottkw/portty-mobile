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
        // Only this run's answers decide a row; a Mac still checking shows only as Checking (UI-SPEC recompute rules).
        let decided = answers.filter { !$0.isChecking }
        let waiting = answers.contains(where: \.isChecking)

        // `{Mac}` is the first Mac in host-list order whose answer decides the row.
        func row(done: (MacAnswer) -> Bool, failed: (MacAnswer) -> Bool,
                 sessions: (MacAnswer) -> Int? = { _ in nil }) -> ChecklistItemStatus {
            if let mac = decided.first(where: done) { return .done(mac: mac.displayName, sessions: sessions(mac)) }
            if let mac = decided.first(where: failed) { return .needsAttention(mac: mac.displayName) }
            return waiting ? .checking : .notCheckedYet
        }

        let account = row(done: \.answeredPortty, failed: { $0.state == .otherAccount })
        let portty = row(done: \.answeredPortty, failed: { $0.state == .notRunningPortty })
        let shared = row(done: \.sharesSomething, failed: \.answeredPortty,
                         sessions: { $0.sessionCount > 0 ? $0.sessionCount : nil })
        return [tailscale, account, portty, shared]
    }
}

private extension MacAnswer {
    /// CONTEXT D-02: a Portty answer from this account (a ready Mac, a nothing-shared Mac seen as Portty, or one
    /// reporting Always-available desktop). A 403 with the Portty marker is another account, not this one.
    var answeredPortty: Bool {
        state == .ready || sharesSomething || (state == .nothingShared && seenPortty)
    }

    var sharesSomething: Bool { state == .ready || desktopAlways }
}
