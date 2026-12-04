import Foundation
import PorttyKit
import SwiftTerm
import Testing
import UIKit
@testable import Portty

/// Plan 04-04: hardware keys in the terminal (IPAD-02). UIKey has no public initializer, so the tests drive
/// `handleHardwareKey` with value inputs and capture what reaches the Mac as TerminalInputTests does.
@MainActor
@Suite("HardwareKeyTests")
struct HardwareKeyTests {
    private static func model(perms: String = "read,write", recorder: SentRecorder) throws -> TerminalSessionModel {
        let name = "HardwareKeyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let script = MacScript(
            probe: MacProbe(
                sessions: [SessionMeta(id: "s1", name: "build", status: "running", url: "https://mac.example.invalid:7444/sessions/s1")],
                desktopAlways: false),
            sessionCaps: ["s1": "CAP"],
            desktopCap: nil,
            terminal: [
                .server(.binary(Data([0x02, 0x00, 0x50, 0x00, 0x18]))),
                .server(.binary(Data([0x20]) + Data(#"{"replay":"full"}"#.utf8))),
                .server(.binary(Data([0x01]) + Data("demo$ ".utf8))),
                .server(.binary(Data([0x20]) + Data(#"{"offset":7}"#.utf8))),
            ] + (0..<20).map { _ in ScriptStep.expectClient("any", { _ in true }) },  // stays open while the test types
            desktop: [],
            sessionInfo: ["s1": SessionInfo(id: "s1", name: "build", status: "running", hostname: "scripted", perms: perms)],
            terminalFont: nil
        )
        let backend = RecordingBackend(inner: ScriptedMacBackend(script: script), recorder: recorder)
        let route = SessionRoute(host: try MacHost("mac.example.invalid"), sessionID: "s1", sessionName: "build")
        return TerminalSessionModel(route: route, backend: backend, defaults: defaults)
    }

    private func wait(_ timeout: Duration = .seconds(60), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    /// The input frames after a short settle, so a doubled send would show.
    private func inputFrames(_ recorder: SentRecorder, count: Int) async throws -> [Data] {
        #expect(await wait { recorder.binaryFrames(startingWith: 0x10).count >= count })
        try await Task.sleep(for: .milliseconds(150))
        return recorder.binaryFrames(startingWith: 0x10)
    }

    @Test func optionShiftSendsMetaWithShiftAsOneFrame() async throws {
        let recorder = SentRecorder()
        let model = try Self.model(recorder: recorder)
        await model.run()
        #expect(await wait { model.status == .live })
        let view = model.terminalView
        #expect(view.handleHardwareKey(usage: .keyboardSemicolon, charactersIgnoringModifiers: ";", modifiers: [.alternate, .shift]))
        #expect(try await inputFrames(recorder, count: 1) == [Data([0x10, 0x1B, 0x3A])])
        // Option+x keeps SwiftTerm's path (it sends ESC x itself).
        #expect(!view.handleHardwareKey(usage: .keyboardX, charactersIgnoringModifiers: "x", modifiers: .alternate))
        await model.stop()
    }

    @Test func cmdChordsPassExceptCmdOptionO() async throws {
        let recorder = SentRecorder()
        let model = try Self.model(recorder: recorder)
        let view = model.terminalView
        #expect(view.handleHardwareKey(usage: .keyboardO, charactersIgnoringModifiers: "o", modifiers: [.command, .alternate]))
        #expect(view.optionAsMetaKey)
        #expect(!view.handleHardwareKey(usage: .keyboardF, charactersIgnoringModifiers: "f", modifiers: .command))
        #expect(!view.handleHardwareKey(usage: .keyboardC, charactersIgnoringModifiers: "c", modifiers: .command))
        #expect(recorder.binaryFrames(startingWith: 0x10).isEmpty)
    }

    @Test func tabShiftTabAndEscapeStaySwiftTerms() throws {
        let model = try Self.model(recorder: SentRecorder())
        let view = model.terminalView
        #expect(!view.handleHardwareKey(usage: .keyboardTab, charactersIgnoringModifiers: "\t", modifiers: []))
        #expect(!view.handleHardwareKey(usage: .keyboardTab, charactersIgnoringModifiers: "\t", modifiers: .shift))
        #expect(!view.handleHardwareKey(usage: .keyboardEscape, charactersIgnoringModifiers: "\u{1B}", modifiers: []))
    }

    @Test func priorityCommandsSendOneFrameEach() async throws {
        let recorder = SentRecorder()
        let model = try Self.model(recorder: recorder)
        await model.run()
        #expect(await wait { model.status == .live })
        let view = model.terminalView
        let priority = (view.keyCommands ?? []).filter(\.wantsPriorityOverSystemBehavior)
        #expect(priority.map { "\($0.input ?? "")|\($0.modifierFlags.rawValue)" }.sorted()
            == ["\t|0", "\t|\(UIKeyModifierFlags.shift.rawValue)", "\(UIKeyCommand.inputEscape)|0"].sorted())
        view.priorityTab()
        view.priorityBackTab()
        view.priorityEscape()
        #expect(try await inputFrames(recorder, count: 3)
            == [Data([0x10, 0x09]), Data([0x10, 0x1B, 0x5B, 0x5A]), Data([0x10, 0x1B])])
        await model.stop()
    }

    @Test func priorityCommandsResolveToTheTerminal() throws {
        let view = try Self.model(recorder: SentRecorder()).terminalView
        for action in [#selector(PorttyTerminalView.priorityTab), #selector(PorttyTerminalView.priorityBackTab),
                       #selector(PorttyTerminalView.priorityEscape)] {
            #expect(view.target(forAction: action, withSender: nil) as? PorttyTerminalView === view)
        }
        // Anything else is SwiftTerm's answer: Paste is always on, Copy needs a selection.
        #expect(view.target(forAction: #selector(UIResponderStandardEditActions.paste(_:)), withSender: nil) as? PorttyTerminalView === view)
        #expect(view.target(forAction: #selector(UIResponderStandardEditActions.copy(_:)), withSender: nil) as? PorttyTerminalView !== view)
    }

    @Test func readOnlyBlocksKeysWithOneToastPerThreeSeconds() async throws {
        let recorder = SentRecorder()
        let model = try Self.model(perms: "read", recorder: recorder)
        await model.run()
        #expect(await wait { model.status == .live && model.isReadOnly })
        let view = model.terminalView
        var clock = ContinuousClock.now
        view.now = { clock }
        var toasts = 0
        view.onBlockedInput = { toasts += 1 }

        #expect(view.handleHardwareKey(usage: .keyboardA, charactersIgnoringModifiers: "a", modifiers: []))
        #expect(view.handleHardwareKey(usage: .keyboardTab, charactersIgnoringModifiers: "\t", modifiers: []))
        #expect(view.handleHardwareKey(usage: .keyboardSemicolon, charactersIgnoringModifiers: ";", modifiers: [.alternate, .shift]))
        view.priorityEscape()
        #expect(toasts == 1)
        clock += .seconds(2.9)
        #expect(view.handleHardwareKey(usage: .keyboardUpArrow, charactersIgnoringModifiers: "", modifiers: []))
        #expect(toasts == 1)
        clock += .seconds(0.2)
        #expect(view.handleHardwareKey(usage: .keyboardB, charactersIgnoringModifiers: "b", modifiers: .control))
        #expect(toasts == 2)
        // A bare modifier is not a blocked key, and Cmd chords still reach the menu commands (Find).
        #expect(!view.handleHardwareKey(usage: .keyboardLeftShift, charactersIgnoringModifiers: "", modifiers: .shift))
        #expect(!view.handleHardwareKey(usage: .keyboardF, charactersIgnoringModifiers: "f", modifiers: .command))
        #expect(toasts == 2)
        try await Task.sleep(for: .milliseconds(200))
        #expect(recorder.binaryFrames(startingWith: 0x10).isEmpty)
        await model.stop()
    }
}
