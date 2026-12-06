import Foundation

/// View Only or Control (the Mac's `ControlMode`, DesktopControlBar.tsx line 39).
public enum DesktopControlMode: String, Sendable, Equatable {
    case view
    case control
}

/// The Mac viewer's bar items (`BarItem`, DesktopControlBar.tsx line 40).
public enum DesktopBarItem: CaseIterable, Sendable, Hashable {
    case picker
    case sendKeys
    case clipboard
    case swap
    case control
}

/// The Mac's `BarState` (DesktopControlBar.tsx lines 42-63), minus accessNeeded, fullscreenAvailable and embedded:
/// this app never had a value for them (no Accessibility signal, no Full Screen item, not the Mac's own tab).
public struct DesktopBarState: Sendable, Equatable {
    public var locked: Bool
    public var reconnecting: Bool
    /// A pick is in flight.
    public var switching: Bool
    public var mode: DesktopControlMode
    /// The hello grants surface choice.
    public var canSurface: Bool
    /// The hello grants the clipboard right.
    public var canClipboard: Bool
    /// The viewer holds the control right.
    public var canControl: Bool
    public var guest: Bool

    public init(
        locked: Bool, reconnecting: Bool, switching: Bool, mode: DesktopControlMode, canSurface: Bool,
        canClipboard: Bool, canControl: Bool = true, guest: Bool = false
    ) {
        self.locked = locked
        self.reconnecting = reconnecting
        self.switching = switching
        self.mode = mode
        self.canSurface = canSurface
        self.canClipboard = canClipboard
        self.canControl = canControl
        self.guest = guest
    }
}

/// The Mac's `ItemAvailability` (DesktopControlBar.tsx lines 65-71).
public struct DesktopItemAvailability: Sendable, Equatable {
    /// This viewer can never use it.
    public var hidden: Bool
    /// It cannot be used now; `reason` says why.
    public var disabled: Bool
    public var reason: String?

    public init(hidden: Bool, disabled: Bool, reason: String?) {
        self.hidden = hidden
        self.disabled = disabled
        self.reason = reason
    }
}

/// A port of the Mac viewer's `barAvailability` (DesktopControlBar.tsx lines 73-104) and the client's `cleanName`
/// (desktopClient.ts line 385). Everything that sends to the Mac is greyed while locked or reconnecting.
public enum DesktopBarAvailability {
    public static func availability(_ state: DesktopBarState) -> [DesktopBarItem: DesktopItemAvailability] {
        Dictionary(uniqueKeysWithValues: DesktopBarItem.allCases.map { ($0, availability($0, state)) })
    }

    public static func availability(_ item: DesktopBarItem, _ s: DesktopBarState) -> DesktopItemAvailability {
        let lost: String? = s.locked ? "Locked" : s.reconnecting ? "Reconnecting" : nil
        func grey(_ reason: String?, hidden: Bool) -> DesktopItemAvailability {
            DesktopItemAvailability(hidden: hidden, disabled: reason != nil, reason: reason)
        }
        // Without the control right nothing that drives the Mac is offered.
        let noControl = !s.canControl
        switch item {
        case .picker:
            return grey(lost ?? (s.switching ? "Switching..." : nil), hidden: !s.canSurface || s.guest)
        case .sendKeys:
            let reason = lost ?? (s.mode == .view ? "Turn on Control first" : nil)
            return grey(reason, hidden: noControl)
        case .clipboard:
            return grey(lost, hidden: !s.canClipboard)
        case .swap:
            return grey(nil, hidden: noControl)
        case .control:
            return grey(lost, hidden: noControl)
        }
    }

    /// Send Keys' Lock Screen item: never for a guest (DesktopControlBar.tsx lines 145-146), so no password is ever
    /// asked for on someone else's Mac.
    public static func offersLockScreen(_ s: DesktopBarState) -> Bool { !s.guest }

    /// A name from the wire: control and format characters and whitespace runs become one space, the ends are trimmed,
    /// and at most 128 characters are kept (T-03-19). Render the result only as `Text`.
    public static func cleanName(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        var space = false
        for scalar in s.unicodeScalars {
            let category = scalar.properties.generalCategory
            if category == .control || category == .format || scalar.properties.isWhitespace {
                space = !out.isEmpty
                continue
            }
            if space { out.append(" ") }
            space = false
            out.append(scalar)
        }
        return String(String(out).prefix(128))
    }
}
