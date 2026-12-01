import Foundation
import PorttyKit
import SwiftTerm
import Testing
import UIKit
@testable import Portty

@MainActor
@Suite("TerminalInputTests")
struct TerminalInputTests {
    private static let opening: [ScriptStep] = [
        .server(.binary(Data([0x02, 0x00, 0x50, 0x00, 0x18]))),
        .server(.binary(Data([0x20]) + Data(#"{"replay":"full"}"#.utf8))),
        .server(.binary(Data([0x01]) + Data("demo$ ".utf8))),
        .server(.binary(Data([0x20]) + Data(#"{"offset":7}"#.utf8))),
    ]

    private static func model(perms: String = "read,write", recorder: SentRecorder) throws -> TerminalSessionModel {
        let script = MacScript(
            probe: MacProbe(
                sessions: [SessionMeta(id: "s1", name: "build", status: "running", url: "https://mac.example.invalid:7444/sessions/s1")],
                desktopAlways: false),
            sessionCaps: ["s1": "CAP"],
            desktopCap: nil,
            terminal: opening,
            desktop: [],
            sessionInfo: ["s1": SessionInfo(id: "s1", name: "build", status: "running", hostname: "scripted", perms: perms)],
            terminalFont: nil
        )
        let name = "TerminalInputTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let backend = RecordingBackend(inner: ScriptedMacBackend(script: script), recorder: recorder)
        let route = SessionRoute(host: try MacHost("mac.example.invalid"), sessionID: "s1", sessionName: "build")
        return TerminalSessionModel(route: route, backend: backend, defaults: defaults)
    }

    private func wait(_ timeout: Duration = .seconds(5), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    private func keyBar(_ model: TerminalSessionModel) throws -> KeyBar {
        try #require(model.terminalView.inputAccessoryView as? KeyBar)
    }

    @Test func ctrlThenTypedCSendsOneFrame() async throws {
        let recorder = SentRecorder()
        let model = try Self.model(recorder: recorder)
        await model.run()
        #expect(await wait { model.status == .live })
        model.terminalView.press(.ctrl)
        #expect(try keyBar(model).button(for: .ctrl)?.isArmed == true)
        model.terminalView.insertText("c")
        #expect(await wait { !recorder.binaryFrames(startingWith: 0x10).isEmpty })
        try await Task.sleep(for: .milliseconds(150))
        #expect(recorder.binaryFrames(startingWith: 0x10) == [Data([0x10, 0x03])])
        #expect(try keyBar(model).button(for: .ctrl)?.isArmed == false)
        await model.stop()
    }

    @Test func escapeKeySendsOneFrame() async throws {
        let recorder = SentRecorder()
        let model = try Self.model(recorder: recorder)
        await model.run()
        #expect(await wait { model.status == .live })
        model.terminalView.press(.escape)
        #expect(await wait { !recorder.binaryFrames(startingWith: 0x10).isEmpty })
        try await Task.sleep(for: .milliseconds(150))
        #expect(recorder.binaryFrames(startingWith: 0x10) == [Data([0x10, 0x1B])])
        await model.stop()
    }

    @Test func readOnlyTypingSendsNothingAndShowsTheToast() async throws {
        let recorder = SentRecorder()
        let model = try Self.model(perms: "read", recorder: recorder)
        await model.run()
        #expect(await wait { model.status == .live && model.isReadOnly })
        #expect(model.terminalView.inputAccessoryView == nil)
        #expect(model.terminalView.inputView != nil)
        model.terminalView.insertText("x")
        model.terminalView.press(.escape)
        try await Task.sleep(for: .milliseconds(200))
        #expect(recorder.binaryFrames(startingWith: 0x10).isEmpty)
        #expect(model.toast == "This session is read-only.")
        await model.stop()
    }

    /// Device finding 4: SwiftTerm's accessory has a keyboard icon that opens its F-key panel instead of hiding the
    /// keyboard. Our bar replaces it and has a Hide Keyboard control.
    @Test func keyBarReplacesSwiftTermsAccessoryInTheFixedOrder() throws {
        let model = try Self.model(recorder: SentRecorder())
        let bar = try keyBar(model)
        #expect(!(model.terminalView.inputAccessoryView is TerminalAccessory))
        #expect(bar.keyButtons.compactMap(\.key) == KeyBarKey.allCases)
        #expect(bar.keyButtons.map(\.accessibilityLabel) == [
            "Escape", "Tab", "Control", "Option", "Shift", "Left Arrow", "Up Arrow", "Down Arrow", "Right Arrow", "Vertical Bar",
        ])
        #expect(bar.hideButton.accessibilityLabel == "Hide Keyboard")
        #expect(bar.frame.height == 52)
    }

    @Test func hideKeyboardResignsTheTerminal() throws {
        let model = try Self.model(recorder: SentRecorder())
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.addSubview(model.container)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        #expect(model.terminalView.becomeFirstResponder())
        try keyBar(model).hideButton.sendActions(for: .touchUpInside)
        #expect(!model.terminalView.isFirstResponder)
    }

    @Test func armedModifierLookAndVoiceOver() throws {
        let model = try Self.model(recorder: SentRecorder())
        let ctrl = try #require(try keyBar(model).button(for: .ctrl))
        ctrl.sendActions(for: .touchUpInside)
        #expect(ctrl.isArmed)
        #expect(ctrl.accessibilityValue == "armed")
        #expect(ctrl.accessibilityTraits.contains(.selected))
        ctrl.sendActions(for: .touchUpInside)
        #expect(!ctrl.isArmed)
        #expect(ctrl.accessibilityValue == nil)
        #expect(!ctrl.accessibilityTraits.contains(.selected))
    }

    @Test func aQuickTapShowsThePressedFillForAtLeast100ms() async throws {
        let model = try Self.model(recorder: SentRecorder())
        let esc = try #require(try keyBar(model).button(for: .escape))
        esc.isHighlighted = true
        esc.isHighlighted = false
        #expect(esc.showsPressed)
        try await Task.sleep(for: .milliseconds(60))
        #expect(esc.showsPressed)
        #expect(await wait(.seconds(1)) { !esc.showsPressed })
    }
}
