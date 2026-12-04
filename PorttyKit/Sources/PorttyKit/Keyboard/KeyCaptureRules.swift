import Foundation

/// The modifier state of one hardware key press, as the DOM KeyboardEvent carries it.
public struct KeyMods: Equatable, Sendable {
    public var shift: Bool
    public var ctrl: Bool
    public var alt: Bool
    public var meta: Bool
    public var caps: Bool

    public init(shift: Bool = false, ctrl: Bool = false, alt: Bool = false, meta: Bool = false, caps: Bool = false) {
        self.shift = shift
        self.ctrl = ctrl
        self.alt = alt
        self.meta = meta
        self.caps = caps
    }
}

/// Where a hardware key goes on a desktop.
public enum KeyRoute: Equatable, Sendable {
    /// To the Mac (a keyEvent).
    case forward
    /// Up the responder chain to the app's menu commands.
    case appShortcut
    /// Ends key capture; never forwarded.
    case releaseChord
    /// Dropped: View Only or a locked Mac.
    case ignore
}

/// Why key capture ended, with the Mac viewer's release reason names (desktopInput.ts ReleaseReason).
public enum KeyReleaseReason: String, Sendable {
    case chord, blur, hidden, disconnect, lock, menu
    case viewOnly = "view-only"
}

/// Key capture routing (CONTEXT D-14, D-15, O-1).
public enum KeyCaptureRules {
    /// Control+Option+Command+Return, the Mac web viewer's own isReleaseChord (Shift not checked, as there).
    public static func isReleaseChord(usage: Int, mods: KeyMods) -> Bool {
        mods.ctrl && mods.alt && mods.meta && usage == 0x28
    }

    /// With capture off a Cmd chord is the app's and any other key goes to the Mac; with capture on everything goes
    /// except the release chord. In View Only or while locked nothing goes.
    public static func route(usage: Int, mods: KeyMods, captureOn: Bool, canControl: Bool) -> KeyRoute {
        if captureOn, isReleaseChord(usage: usage, mods: mods) { return .releaseChord }
        if !captureOn, mods.meta { return .appShortcut }
        return canControl ? .forward : .ignore
    }

    /// The "Cmd shortcuts work in Portty here" hint: a Cmd chord with capture off that no desktop shortcut uses (New
    /// Window, Close Window, Go 1 to 9, Previous and Next Item).
    public static func showsCmdHint(usage: Int, mods: KeyMods, captureOn: Bool) -> Bool {
        guard mods.meta, !captureOn, !HIDKeyCodes.isModifier(usage: usage) else { return false }
        if usage == 0x11 || usage == 0x1A || (0x1E...0x26).contains(usage) { return false }
        if mods.shift, usage == 0x2F || usage == 0x30 { return false }
        return true
    }
}
