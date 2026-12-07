import Foundation
import Observation

/// The experimental iPhone Duo laptop mode setting (CONTEXT D-16): one Bool per device, default off, no iCloud sync.
/// The repo's enum-plus-injected-defaults convention (like TerminalFontSize), not the SwiftUI storage wrapper.
enum LaptopMode {
    static let key = "duo.laptopMode"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key)
    }

    static func setEnabled(_ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: key)
    }

    /// The Settings section exists only where a hinge was reported for the scene (absent, not disabled, elsewhere).
    static func isToggleVisible(hingeAvailable: Bool) -> Bool {
        hingeAvailable
    }
}

/// The setting as one observable value, so a change in Settings takes effect at once in every window.
@MainActor
@Observable
final class LaptopModePreference {
    static let shared = LaptopModePreference()

    @ObservationIgnored private let defaults: UserDefaults
    private(set) var isEnabled: Bool

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = LaptopMode.isEnabled(defaults: defaults)
    }

    func set(_ on: Bool) {
        LaptopMode.setEnabled(on, defaults: defaults)
        isEnabled = on
    }
}
