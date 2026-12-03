import Foundation

/// Send Keys (CONTEXT D-14).
public enum SendKeysChord: CaseIterable, Sendable {
    case cmdTab, cmdSpace, missionControl, previousSpace, nextSpace, lockScreen

    public var codes: [String] { [] }

    public var title: String { "" }

    public var subtitle: String? { nil }
}
