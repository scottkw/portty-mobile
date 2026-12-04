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

    /// HOST-SHORTCUTS-SPEC: the Ctrl+Cmd+Arrow Mac from the Phase 3 device check.
    static let remapped: [String: HostShortcut] = [
        "spaceLeft": HostShortcut(keys: ["ControlLeft", "MetaLeft", "ArrowLeft"], enabled: true),
        "spaceRight": HostShortcut(keys: ["ControlLeft", "MetaLeft", "ArrowRight"], enabled: true),
    ]

    @Test func withNoMapTheChordsAreTheV201Constants() {
        for chord in SendKeysChord.allCases {
            #expect(chord.resolve(nil) == .send(chord.codes))
            #expect(chord.resolve([:]) == .send(chord.codes))
        }
    }

    @Test func aRemappedSpaceUsesTheMacsChord() {
        #expect(SendKeysChord.previousSpace.resolve(Self.remapped) == .send(["ControlLeft", "MetaLeft", "ArrowLeft"]))
        #expect(SendKeysChord.nextSpace.resolve(Self.remapped) == .send(["ControlLeft", "MetaLeft", "ArrowRight"]))
        for chord in [SendKeysChord.cmdTab, .cmdSpace, .missionControl, .lockScreen] {
            #expect(chord.resolve(Self.remapped) == .send(chord.codes))
        }
    }

    @Test func anActionTheMacTurnedOffIsOff() {
        let map = ["spaceLeft": HostShortcut(keys: [], enabled: false)]
        #expect(SendKeysChord.previousSpace.resolve(map) == .off)
        #expect(SendKeysChord.nextSpace.resolve(map) == .send(["ControlLeft", "ArrowRight"]))
        #expect(SendKeysChord.offCaption == "Turned off on this Mac")
    }

    @Test func enabledWithNoKeysFallsBack() {
        let map = ["missionControl": HostShortcut(keys: [], enabled: true)]
        #expect(SendKeysChord.missionControl.resolve(map) == .send(["ControlLeft", "ArrowUp"]))
    }

    @Test func actionNames() {
        #expect(SendKeysChord.allCases.map(\.action) == [
            "appSwitcher", "spotlight", "missionControl", "spaceLeft", "spaceRight", "lockScreen",
        ])
    }
}
