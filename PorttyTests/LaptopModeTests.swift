import Foundation
import Testing
import PorttyKit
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

    /// Plan 06-06: the laptop desktop's web view spans stage, fold and pad; the pad is the lower region inset 8 points,
    /// down to the key row strip; nothing outside laptop mode.
    @Test func laptopDesktopLayout() {
        let laptop = DuoArrangement(
            mode: .laptop, content: CGRect(x: 0, y: 0, width: 834, height: 584),
            fold: CGRect(x: 0, y: 585, width: 834, height: 40), lower: CGRect(x: 0, y: 626, width: 834, height: 568))
        let layout = DesktopScreen.laptopLayout(laptop)
        #expect(layout?.frame == CGRect(x: 0, y: 0, width: 834, height: 1134))
        #expect(layout?.stage == laptop.content)
        #expect(layout?.fold == laptop.fold)
        #expect(layout?.pad == CGRect(x: 8, y: 634, width: 818, height: 500))
        #expect(layout?.json.hasPrefix(#"{"on":true,"stage":{"x":0.0,"y":0.0,"w":834.0,"h":584.0}"#) == true)
        #expect(DesktopScreen.laptopLayout(DuoArrangement(mode: .standard, content: laptop.content)) == nil)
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
