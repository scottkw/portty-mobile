import Foundation

/// Send Keys (CONTEXT D-14): system shortcuts the soft keyboard cannot type, as the Mac viewer's menu sends them.
/// The page taps each chord unchanged (createPhoneInput.chord): every code down in order, then up in reverse.
public enum SendKeysChord: CaseIterable, Sendable {
    case cmdTab, cmdSpace, missionControl, previousSpace, nextSpace, lockScreen

    /// Verbatim from DesktopSendKeysMenu.tsx lines 7-13 (Mac v2.0.1): CMD_TAB, CMD_SPACE, MISSION_CONTROL,
    /// PREVIOUS_SPACE, NEXT_SPACE and LOCK_SCREEN.
    public var codes: [String] {
        switch self {
        case .cmdTab: ["MetaLeft", "Tab"]
        case .cmdSpace: ["MetaLeft", "Space"]
        case .missionControl: ["ControlLeft", "ArrowUp"]
        case .previousSpace: ["ControlLeft", "ArrowLeft"]
        case .nextSpace: ["ControlLeft", "ArrowRight"]
        case .lockScreen: ["ControlLeft", "MetaLeft", "KeyQ"]
        }
    }

    /// The menu item (UI-SPEC Send Keys menu).
    public var title: String {
        switch self {
        case .cmdTab: "Cmd+Tab"
        case .cmdSpace: "Cmd+Space"
        case .missionControl: "Mission Control"
        case .previousSpace: "Previous Space"
        case .nextSpace: "Next Space"
        case .lockScreen: "Lock Screen..."
        }
    }

    public var subtitle: String? { self == .lockScreen ? "Ctrl+Cmd+Q" : nil }
}
