import Foundation

/// One entry of the Mac's optional hello `shortcuts` map (HOST-SHORTCUTS-SPEC): W3C codes, modifiers first; `keys` is
/// empty when the action is off.
public struct HostShortcut: Sendable, Equatable {
    public let keys: [String]
    public let enabled: Bool

    public init(keys: [String], enabled: Bool) {
        self.keys = keys
        self.enabled = enabled
    }
}

/// Send Keys (CONTEXT D-14): system shortcuts the soft keyboard cannot type, as the Mac viewer's menu sends them.
/// The page taps each chord unchanged (createPhoneInput.chord): every code down in order, then up in reverse.
public enum SendKeysChord: CaseIterable, Sendable {
    case cmdTab, cmdSpace, missionControl, previousSpace, nextSpace, lockScreen

    /// The fallback when the Mac reports no chord for this item (Portty v2.0.x Macs report none).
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

    /// The Mac's action name for this item in the hello `shortcuts` map.
    public var action: String {
        switch self {
        case .cmdTab: "appSwitcher"
        case .cmdSpace: "spotlight"
        case .missionControl: "missionControl"
        case .previousSpace: "spaceLeft"
        case .nextSpace: "spaceRight"
        case .lockScreen: "lockScreen"
        }
    }

    public enum Resolved: Sendable, Equatable {
        case send([String])
        case off
    }

    /// What this item sends on a Mac with this map: the Mac's chord, off when the Mac turned it off, else the v2.0.1
    /// constant (no map, no entry, or enabled with no keys).
    public func resolve(_ shortcuts: [String: HostShortcut]?) -> Resolved {
        guard let entry = shortcuts?[action] else { return .send(codes) }
        guard entry.enabled else { return .off }
        return .send(entry.keys.isEmpty ? codes : entry.keys)
    }

    public static let offCaption = "Turned off on this Mac"
}
