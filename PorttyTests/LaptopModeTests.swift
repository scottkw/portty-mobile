import Foundation
import Testing
import UIKit
@testable import Portty

/// Plan 06-05 (DUO-05): the laptop mode setting, the key bar's placement and the viewport above the keyboard stack.
@MainActor
@Suite("LaptopModeTests")
struct LaptopModeTests {
    private func withSuite(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "LaptopModeTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test func defaultOff() throws {
        try withSuite { defaults in
            #expect(LaptopMode.isEnabled(defaults: defaults) == false)
            LaptopMode.setEnabled(true, defaults: defaults)
            #expect(defaults.object(forKey: "duo.laptopMode") as? Bool == true)
            #expect(LaptopMode.isEnabled(defaults: defaults))
        }
    }

    @Test func preferenceIsLive() throws {
        try withSuite { defaults in
            let preference = LaptopModePreference(defaults: defaults)
            #expect(preference.isEnabled == false)
            preference.set(true)
            #expect(preference.isEnabled)
            #expect(defaults.bool(forKey: LaptopMode.key))
            // A second window's preference on the same defaults starts where the first left it.
            #expect(LaptopModePreference(defaults: defaults).isEnabled)
        }
    }

    @Test func toggleVisibility() {
        #expect(LaptopMode.isToggleVisible(hingeAvailable: false) == false)
        #expect(LaptopMode.isToggleVisible(hingeAvailable: true))
    }

    @Test func keyBarPlacement() {
        let view = PorttyTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        let bar = KeyBar(terminalView: view, haptics: ActivityAndHapticTests.RecordingHaptics())
        view.keyBar = bar
        #expect(view.inputAccessoryView === bar)
        view.keyBarHostedDirectly = true
        #expect(view.inputAccessoryView == nil)
        view.keyBarHostedDirectly = false
        #expect(view.inputAccessoryView === bar)
        view.isReadOnly = true
        #expect(view.inputAccessoryView == nil)
        view.keyBarHostedDirectly = true
        #expect(view.inputAccessoryView == nil)
    }

    /// Both key bars of one terminal follow the one-shot modifiers (the KeyBar callback is chained, not replaced).
    @Test func bothKeyBarsShowArmedModifiers() {
        let view = PorttyTerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        let haptics = ActivityAndHapticTests.RecordingHaptics()
        let accessory = KeyBar(terminalView: view, haptics: haptics)
        let laptop = KeyBar(terminalView: view, haptics: haptics)
        view.press(.ctrl)
        #expect(accessory.button(for: .ctrl)?.isArmed == true)
        #expect(laptop.button(for: .ctrl)?.isArmed == true)
    }

    @Test func reservedAboveKeyboard() {
        #expect(GridScrollContainer.viewportHeight(bounds: 500, keyboardTop: 400, reserved: 104) == 296)
        #expect(GridScrollContainer.viewportHeight(bounds: 500, keyboardTop: nil, reserved: 104) == 500)
        #expect(GridScrollContainer.viewportHeight(bounds: 500, keyboardTop: 400, reserved: 0) == 400)
        #expect(GridScrollContainer.viewportHeight(bounds: 300, keyboardTop: 700, reserved: 104) == 300)
        #expect(GridScrollContainer(terminalView: PorttyTerminalView(frame: .zero)).reservedAboveKeyboard == 0)
    }
}
