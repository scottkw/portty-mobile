import Testing
@testable import PorttyKit

/// The desktop key row's one-shot Ctrl, Opt and Cmd (CONTEXT D-13). The wire names are the KeyboardEvent codes the
/// page's createPhoneInput takes, in the order the Mac's iPhone viewer puts them down (DesktopPhoneLayer.tsx).
@Suite("DesktopModifierStateTests")
struct DesktopModifierStateTests {
    @Test func armCtrlThenConsumeYieldsCtrlAndLeavesNothingArmed() {
        var state = DesktopModifierState()
        state.toggle(.ctrl)
        #expect(state.armed.contains(.ctrl))
        #expect(state.consume() == .ctrl)
        #expect(state == DesktopModifierState())
        #expect(!state.armed.contains(.ctrl))
    }

    @Test func severalCanBeArmedAtOnce() {
        var state = DesktopModifierState()
        state.toggle(.cmd)
        state.toggle(.ctrl)
        #expect(state.armed == [.ctrl, .cmd])
        #expect(state.consume() == [.ctrl, .cmd])
    }

    @Test func tappingAnArmedKeyDisarmsIt() {
        var state = DesktopModifierState()
        state.toggle(.opt)
        state.toggle(.opt)
        #expect(!state.armed.contains(.opt))
        #expect(state.consume().isEmpty)
    }

    @Test func consumeWithNothingArmedYieldsNoModifiers() {
        var state = DesktopModifierState()
        #expect(state.consume().isEmpty)
        #expect(DesktopModifiers().codes.isEmpty)
    }

    @Test func wireCodesGoDownControlAltMeta() {
        #expect(DesktopModifiers([.cmd, .opt, .ctrl]).codes == ["ControlLeft", "AltLeft", "MetaLeft"])
        #expect(DesktopModifiers.cmd.codes == ["MetaLeft"])
    }
}

/// Send Keys' chords, byte for byte the Mac viewer's (DesktopSendKeysMenu.tsx lines 7-13, v2.0.1).
@Suite("SendKeysChordTests")
struct SendKeysChordTests {
    @Test func theChordsAreTheMacViewerConstants() {
        #expect(SendKeysChord.cmdTab.codes == ["MetaLeft", "Tab"])
        #expect(SendKeysChord.cmdSpace.codes == ["MetaLeft", "Space"])
        #expect(SendKeysChord.missionControl.codes == ["ControlLeft", "ArrowUp"])
        #expect(SendKeysChord.previousSpace.codes == ["ControlLeft", "ArrowLeft"])
        #expect(SendKeysChord.nextSpace.codes == ["ControlLeft", "ArrowRight"])
        #expect(SendKeysChord.lockScreen.codes == ["ControlLeft", "MetaLeft", "KeyQ"])
    }

    /// UI-SPEC Send Keys menu: this order, Lock Screen... last with its subtitle.
    @Test func theMenuReadsInUISpecOrder() {
        #expect(SendKeysChord.allCases.map(\.title) == [
            "Cmd+Tab", "Cmd+Space", "Mission Control", "Previous Space", "Next Space", "Lock Screen...",
        ])
        #expect(SendKeysChord.allCases.map(\.subtitle) == [nil, nil, nil, nil, nil, "Ctrl+Cmd+Q"])
    }
}
