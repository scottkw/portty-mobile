import Foundation

/// Desktop Options > Touch: what one finger does on the desktop stage (CONTEXT D-15, UI-SPEC Touch).
enum DesktopTouchMode: String, CaseIterable {
    /// Relative moves, clicks at the Mac pointer (the Mac's iPhone viewer).
    case trackpad
    /// Clicks where the finger lands.
    case direct
}

/// The touch mode, remembered per device. It is not a secret, so it lives in the defaults database, and this is the only
/// desktop setting that is stored at all: sound and View Only or Control start fresh on every connection (D-18, D-20).
struct DesktopTouchModeStore {
    static let key = "desktop.touchMode"

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Trackpad until the user picks Direct Touch; an unreadable value reads as trackpad.
    var mode: DesktopTouchMode {
        get { defaults.string(forKey: Self.key).flatMap(DesktopTouchMode.init(rawValue:)) ?? .trackpad }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.key) }
    }
}
