import Foundation

/// What a session's activity banner says (UI-SPEC "Activity banner").
public enum ActivityKind: Equatable, Sendable {
    case bell
    case message(String)
    case progressStarted
    case progressComplete
    case progressError(percent: Int?)
    case progressPaused(percent: Int?)
}
