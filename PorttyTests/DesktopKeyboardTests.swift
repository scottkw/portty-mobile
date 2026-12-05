import Foundation
import PorttyKit
import Testing
import UIKit
@testable import Portty

/// The native half of the desktop keyboard: the hidden responder sends small typed commands (text, key) through the
/// model and the page encodes them (DesktopViewer keyInput.test.ts). Nothing here builds an input frame.
@MainActor
@Suite("DesktopKeyboardTests")
struct DesktopKeyboardTests {
    /// Every command the model posts to the page, decoded.
    final class Posted {
        var all: [[String: Any]] = []
        /// The input commands only (text, key, chord), with the command name under "c".
        var input: [[String: Any]] { all.filter { ["text", "key", "chord"].contains($0["c"] as? String) } }
    }

    private static func event(_ e: String, _ d: String) -> String { #"{"v":1,"t":"event","e":"\#(e)","d":\#(d)}"# }

    /// A model whose hello granted control (so it is in Control), with its posts recorded.
    private static func model(control: Bool = true) async throws -> (DesktopSessionModel, Posted) {
        let backend = ScriptedMacBackend(script: MacScript(
            probe: MacProbe(sessions: [], desktopAlways: true), sessionCaps: [:], desktopCap: "SCRIPTED-DESKTOP-CAP-5e1b",
            terminal: [], desktop: [], desktopOpenFailures: []))
        let name = "DesktopKeyboardTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let model = DesktopSessionModel(
            host: try MacHost("mac.example.invalid"), backend: backend, touchStore: DesktopTouchModeStore(defaults: defaults))
        let posted = Posted()
        model.post = { text in
            if let fields = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
                posted.all.append(fields)
            }
        }
        _ = await model.handle(event(
            "rights", #"{"control":\#(control),"clipboard":true,"surface":true,"unlock":false,"audio":false}"#))
        posted.all.removeAll()
        return (model, posted)
    }

    /// T-03-25: nothing the keyboard offers may rewrite what reaches the Mac.
    @Test func theResponderNeverAutocorrectsCapitalizesOrSubstitutes() async throws {
        let (model, _) = try await Self.model()
        let input = DesktopKeyInput(model: model)
        #expect(input.autocorrectionType == .no)
        #expect(input.autocapitalizationType == UITextAutocapitalizationType.none)
        #expect(input.spellCheckingType == .no)
        #expect(input.smartQuotesType == .no)
        #expect(input.smartDashesType == .no)
        #expect(input.smartInsertDeleteType == .no)
        #expect(input.keyboardType == .default)
        #expect(input.hasText)
        #expect(input.canBecomeFirstResponder)
    }

    @Test func typingASendsExactlyOneTextCommand() async throws {
        let (model, posted) = try await Self.model()
        DesktopKeyInput(model: model).insertText("a")
        #expect(posted.input.count == 1)
        #expect(posted.input.first?["c"] as? String == "text")
        #expect(posted.input.first?["s"] as? String == "a")
    }

    @Test func backspaceAndReturnGoAsKeys() async throws {
        let (model, posted) = try await Self.model()
        let input = DesktopKeyInput(model: model)
        input.deleteBackward()
        input.insertText("\n")
        #expect(posted.input.map { $0["c"] as? String } == ["key", "key"])
        #expect(posted.input.map { $0["code"] as? String } == ["Backspace", "Enter"])
    }

    /// Dictated or pasted-in text with a line break: the text around it goes as text, the break as Return.
    @Test func aNewlineInsideTextIsTheReturnKey() async throws {
        let (model, posted) = try await Self.model()
        DesktopKeyInput(model: model).insertText("ls\npwd")
        #expect(posted.input.map { $0["c"] as? String } == ["text", "key", "text"])
        #expect(posted.input.map { ($0["s"] ?? $0["code"]) as? String } == ["ls", "Enter", "pwd"])
    }

    @Test func viewOnlySendsNoKeysAndTakesTheKeyboardAway() async throws {
        let (model, posted) = try await Self.model()
        var hidden = false
        model.setKeyboard = { up in hidden = !up }
        model.keyboardUp = true
        model.setMode(.view)
        #expect(hidden)
        DesktopKeyInput(model: model).insertText("a")
        #expect(posted.input.isEmpty)
    }

    @Test func withoutTheControlRightNothingIsSent() async throws {
        let (model, posted) = try await Self.model(control: false)
        DesktopKeyInput(model: model).deleteBackward()
        #expect(posted.input.isEmpty)
    }

    @Test func theKeyboardToggleSaysWhatItWillDo() {
        let down = DesktopToolbar.keyboardGlyph(up: false)
        let up = DesktopToolbar.keyboardGlyph(up: true)
        #expect([down.symbol, down.label] == ["keyboard", "Show Keyboard"])
        #expect([up.symbol, up.label] == ["keyboard.chevron.compact.down", "Hide Keyboard"])
    }

    // MARK: Key row (Task 2)

    private static func tap(_ button: UIButton) { button.sendActions(for: .touchUpInside) }
    private static func mods(_ command: [String: Any]) -> [String] { command["mods"] as? [String] ?? [] }

    @Test func escAndTabCarryTheArmedModifiersWhichThenDisarm() async throws {
        let (model, posted) = try await Self.model()
        let input = DesktopKeyInput(model: model)
        let row = input.keyRow
        Self.tap(row.button(for: .ctrl))
        #expect(row.button(for: .ctrl).isArmed)
        Self.tap(row.button(for: .escape))
        Self.tap(row.button(for: .tab))
        #expect(posted.input.map { $0["code"] as? String } == ["Escape", "Tab"])
        #expect(posted.input.map(Self.mods) == [["ControlLeft"], []])
        #expect(!row.button(for: .ctrl).isArmed)
    }

    @Test func theArrowsSendArrowKeys() async throws {
        let (model, posted) = try await Self.model()
        let input = DesktopKeyInput(model: model)
        for key in [DesktopRowKey.left, .up, .down, .right] { Self.tap(input.keyRow.button(for: key)) }
        #expect(posted.input.map { $0["code"] as? String } == ["ArrowLeft", "ArrowUp", "ArrowDown", "ArrowRight"])
    }

    /// Cmd armed and then typing v sends Cmd+V (the page makes the chord), once, and Cmd disarms.
    @Test func cmdArmedThenTypingVSendsVWithMetaOnceAndDisarms() async throws {
        let (model, posted) = try await Self.model()
        let input = DesktopKeyInput(model: model)
        let cmd = input.keyRow.button(for: .cmd)
        Self.tap(cmd)
        #expect(cmd.accessibilityValue == "armed")
        #expect(cmd.accessibilityTraits.contains(.selected))
        input.insertText("v")
        input.insertText("x")
        #expect(posted.input.map { $0["s"] as? String } == ["v", "x"])
        #expect(posted.input.map(Self.mods) == [["MetaLeft"], []])
        #expect(!cmd.isArmed)
        #expect(cmd.accessibilityValue == nil)
    }

    @Test func severalModifiersGoTogetherAndBackspaceConsumesThem() async throws {
        let (model, posted) = try await Self.model()
        let input = DesktopKeyInput(model: model)
        Self.tap(input.keyRow.button(for: .opt))
        Self.tap(input.keyRow.button(for: .cmd))
        Self.tap(input.keyRow.button(for: .ctrl))
        // Tapping an armed key disarms it.
        Self.tap(input.keyRow.button(for: .ctrl))
        input.deleteBackward()
        #expect(posted.input.map { $0["code"] as? String } == ["Backspace"])
        #expect(posted.input.map(Self.mods) == [["AltLeft", "MetaLeft"]])
    }

    @Test func theKeyRowIsTheAccessoryOnlyInControl() async throws {
        let (model, _) = try await Self.model()
        let input = DesktopKeyInput(model: model)
        #expect(input.inputAccessoryView === input.keyRow)
        model.setMode(.view)
        #expect(input.inputAccessoryView == nil)
    }

    /// The Hide key resigns the responder, and the keyboard going down disarms (nothing waits for a key that can't come).
    @Test func theHideKeyResignsAndDisarms() async throws {
        let (model, _) = try await Self.model()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let input = DesktopKeyInput(model: model)
        window.addSubview(input)
        window.isHidden = false
        defer { window.isHidden = true }
        #expect(input.becomeFirstResponder())
        #expect(model.keyboardUp)
        Self.tap(input.keyRow.button(for: .cmd))
        Self.tap(input.keyRow.hideButton)
        #expect(!input.isFirstResponder)
        #expect(!model.keyboardUp)
        #expect(!input.keyRow.button(for: .cmd).isArmed)
    }

    /// F1: the lock cover hides the desktop's soft keyboard through show(_:) and shows it again when it lifts.
    @Test func theLockCoverHidesAndRestoresTheDesktopKeyboard() async throws {
        let (model, _) = try await Self.model()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousKey = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let input = DesktopKeyInput(model: model)
        window.addSubview(input)
        window.isHidden = false
        window.makeKey()
        defer {
            window.isHidden = true
            previousKey?.makeKey()
        }
        #expect(input.becomeFirstResponder())
        let cover = LockCoverHost.CoverWindow()
        cover.show(.privacy, over: window, animated: false)
        #expect(!input.isFirstResponder)
        #expect(!model.keyboardUp)
        cover.show(nil, over: nil, animated: false)
        #expect(input.isFirstResponder)
        #expect(model.keyboardUp)
    }

    /// UI-SPEC order and VoiceOver labels: Esc, Tab, Ctrl, Opt, Cmd, the arrows, Send Keys, then the pinned Hide key.
    @Test func theKeysAreInTheFixedOrderWithTheirLabels() async throws {
        let (model, _) = try await Self.model()
        let row = DesktopKeyInput(model: model).keyRow
        #expect(DesktopKeyRow.height == 52)
        #expect(row.rowButtons.map(\.accessibilityLabel) == [
            "Escape", "Tab", "Control", "Option", "Command", "Left Arrow", "Up Arrow", "Down Arrow", "Right Arrow",
            "Send Keys",
        ])
        #expect(row.hideButton.accessibilityLabel == "Hide Keyboard")
    }

    /// UI-SPEC backstop (overflow): on 320 to 393 pt wide iPhones the row scrolls, the Hide key stays pinned inside the
    /// bar, and no key is clipped or shrunk.
    @Test(arguments: [320.0, 375.0, 393.0])
    func onNarrowIPhonesTheRowScrollsAndNoKeyShrinks(width: Double) async throws {
        let (model, _) = try await Self.model()
        let row = DesktopKeyInput(model: model).keyRow
        row.frame = CGRect(x: 0, y: 0, width: width, height: DesktopKeyRow.height)
        row.layoutIfNeeded()
        let widths: [CGFloat] = [40, 40, 40, 40, 40, 36, 36, 36, 36, 44]
        #expect(row.rowButtons.map(\.frame.width) == widths)
        #expect(row.rowButtons.allSatisfy { $0.frame.height == 44 })
        #expect(row.hideButton.frame.size == CGSize(width: 44, height: 44))
        #expect(row.hideButton.frame.maxX <= width - 4)
        // Keys and gaps are wider than the space left of the Hide key, so the row scrolls rather than shrinking.
        #expect(row.scrollView.contentSize.width > row.scrollView.bounds.width)
        #expect(row.scrollView.frame.maxX <= row.hideButton.frame.minX)
    }

    // MARK: Send Keys (Task 3)

    private static func chords(_ posted: Posted) -> [[String]] {
        posted.input.filter { $0["c"] as? String == "chord" }.map { $0["codes"] as? [String] ?? [] }
    }

    @Test func eachSendKeysItemSendsItsChordAtOnce() async throws {
        let (model, posted) = try await Self.model()
        #expect(model.sendKeys == SendKeysAvailability(enabled: true, caption: nil))
        for chord in SendKeysChord.allCases where chord != .lockScreen { model.sendKeys(chord) }
        #expect(Self.chords(posted) == [
            ["MetaLeft", "Tab"], ["MetaLeft", "Space"], ["ControlLeft", "ArrowUp"], ["ControlLeft", "ArrowLeft"],
            ["ControlLeft", "ArrowRight"],
        ])
    }

    @Test func lockScreenSendsNothingUntilTheAlertsLockScreen() async throws {
        let (model, posted) = try await Self.model()
        model.sendKeys(.lockScreen)
        #expect(model.confirmingLock)
        #expect(posted.input.isEmpty)
        model.confirmLock()
        #expect(!model.confirmingLock)
        #expect(Self.chords(posted) == [["ControlLeft", "MetaLeft", "KeyQ"]])
        #expect(DesktopSessionModel.lockAlert.title == "Lock This Mac")
        #expect(DesktopSessionModel.lockAlert.message
            == "The Mac will lock. To unlock it from here, you'll need the Mac's password.")
        #expect([DesktopSessionModel.lockAlert.confirm, DesktopSessionModel.lockAlert.cancel] == ["Lock Screen", "Don't Lock"])
    }

    /// Don't Lock is the alert's cancel: it only closes the alert.
    @Test func dontLockSendsNothing() async throws {
        let (model, posted) = try await Self.model()
        model.sendKeys(.lockScreen)
        #expect(model.confirmingLock)
        model.confirmingLock = false
        #expect(posted.input.isEmpty)
    }

    @Test func inAWindowShareEveryItemIsDisabledWithTheCaption() async throws {
        let (model, posted) = try await Self.model()
        _ = await model.handle(Self.event("surface", #"{"kind":"window","id":7,"name":"Notes","reason":""}"#))
        #expect(model.sendKeys == SendKeysAvailability(
            enabled: false, caption: "Not available in a window share. Show a display to use these."))
        model.sendKeys(.cmdTab)
        model.sendKeys(.lockScreen)
        #expect(!model.confirmingLock)
        // A window share must not grant more than a window: even a confirm already showing sends nothing.
        model.confirmLock()
        #expect(posted.input.isEmpty)
    }

    @Test(arguments: [
        #"{"v":1,"t":"event","e":"state","d":{"s":"locked"}}"#,
        #"{"v":1,"t":"event","e":"status","d":{"s":"reconnecting"}}"#,
    ])
    func whileLockedOrReconnectingEveryItemIsDisabled(event: String) async throws {
        let (model, posted) = try await Self.model()
        _ = await model.handle(event)
        #expect(model.sendKeys == SendKeysAvailability(enabled: false, caption: nil))
        model.sendKeys(.missionControl)
        #expect(posted.input.isEmpty)
    }

    @Test func viewOnlyHidesSendKeys() async throws {
        let (model, _) = try await Self.model()
        model.setMode(.view)
        #expect(model.sendKeys == nil)
        let (noControl, _) = try await Self.model(control: false)
        #expect(noControl.sendKeys == nil)
    }

    /// The key row's Send Keys key opens its menu on a tap, built from the same chords and availability.
    @Test func theKeyRowSendKeysMenuFollowsTheModel() async throws {
        let (model, _) = try await Self.model()
        let row = DesktopKeyInput(model: model).keyRow
        #expect(row.sendKeysButton.showsMenuAsPrimaryAction)
        #expect(row.sendKeysButton.menu != nil)
        let actions = { (elements: [UIMenuElement]) in
            elements.flatMap { ($0 as? UIMenu)?.children ?? [$0] }.compactMap { $0 as? UIAction }
        }
        let enabled = actions(DesktopKeyRow.sendKeysMenu(model))
        #expect(enabled.map(\.title) == SendKeysChord.allCases.map(\.title))
        #expect(enabled.last?.subtitle == "Ctrl+Cmd+Q")
        #expect(enabled.allSatisfy { !$0.attributes.contains(.disabled) })

        _ = await model.handle(Self.event("surface", #"{"kind":"window","id":7,"name":"Notes","reason":""}"#))
        let windowShare = actions(DesktopKeyRow.sendKeysMenu(model))
        #expect(windowShare.allSatisfy { $0.attributes.contains(.disabled) })
        #expect(windowShare.last?.title == DesktopSessionModel.windowShareCaption)
    }

    // MARK: The Mac's reported shortcuts (04-14)

    private static func rights(shortcuts: String?) -> String {
        let fields = #""control":true,"clipboard":true,"surface":true,"unlock":false,"audio":false"#
        return event("rights", "{\(fields)\(shortcuts.map { #","shortcuts":\#($0)"# } ?? "")}")
    }

    /// HOST-SHORTCUTS-SPEC: the Ctrl+Cmd+Arrow Mac from the Phase 3 device check (plus a Lock Screen chord to prove the
    /// alert's confirm resolves too).
    private static let remapped = #"{"spaceLeft":{"keys":["ControlLeft","MetaLeft","ArrowLeft"],"enabled":true},"spaceRight":{"keys":["ControlLeft","MetaLeft","ArrowRight"],"enabled":true},"lockScreen":{"keys":["ControlLeft","MetaLeft","KeyL"],"enabled":true}}"#

    @Test func sendKeysUsesTheMacsReportedChords() async throws {
        let (model, posted) = try await Self.model()
        _ = await model.handle(Self.rights(shortcuts: Self.remapped))
        model.sendKeys(.previousSpace)
        model.sendKeys(.nextSpace)
        model.sendKeys(.missionControl)
        model.sendKeys(.lockScreen)
        model.confirmLock()
        #expect(Self.chords(posted) == [
            ["ControlLeft", "MetaLeft", "ArrowLeft"], ["ControlLeft", "MetaLeft", "ArrowRight"], ["ControlLeft", "ArrowUp"],
            ["ControlLeft", "MetaLeft", "KeyL"],
        ])
    }

    @Test func aTurnedOffItemIsDisabledAndSendsNothing() async throws {
        let (model, posted) = try await Self.model()
        _ = await model.handle(Self.rights(shortcuts: #"{"spaceLeft":{"keys":[],"enabled":false}}"#))
        let actions = DesktopKeyRow.sendKeysMenu(model).flatMap { ($0 as? UIMenu)?.children ?? [$0] }.compactMap { $0 as? UIAction }
        let previous = actions.first { $0.title == "Previous Space" }
        #expect(previous?.attributes.contains(.disabled) == true)
        #expect(previous?.subtitle == "Turned off on this Mac")
        #expect(actions.filter { $0.title != "Previous Space" }.allSatisfy { !$0.attributes.contains(.disabled) })
        #expect(model.isOff(.previousSpace))
        #expect(!model.isOff(.nextSpace))
        model.sendKeys(.previousSpace)
        #expect(Self.chords(posted).isEmpty)
    }

    /// The map belongs to one hello: a later hello without the field puts every item back on the v2.0.1 chords.
    @Test func aNewHelloWithoutShortcutsRestoresTheDefaults() async throws {
        let (model, posted) = try await Self.model()
        _ = await model.handle(Self.rights(shortcuts: Self.remapped))
        _ = await model.handle(Self.rights(shortcuts: nil))
        model.sendKeys(.previousSpace)
        #expect(Self.chords(posted) == [["ControlLeft", "ArrowLeft"]])
    }
}
