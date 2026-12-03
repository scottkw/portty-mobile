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
}
