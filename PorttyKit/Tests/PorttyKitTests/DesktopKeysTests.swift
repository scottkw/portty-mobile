import Testing
@testable import PorttyKit

/// The desktop key row's one-shot Ctrl, Opt and Cmd (CONTEXT D-13). The wire names are the KeyboardEvent codes the
/// page's createPhoneInput takes, in the order the Mac's iPhone viewer puts them down (DesktopPhoneLayer.tsx).
@Suite("DesktopModifierStateTests")
struct DesktopModifierStateTests {
    @Test func armCtrlThenConsumeYieldsCtrlAndLeavesNothingArmed() {
        var state = DesktopModifierState()
        state.toggle(.ctrl)
        #expect(state.ctrl)
        #expect(state.consume() == .ctrl)
        #expect(state == DesktopModifierState())
        #expect(!state.ctrl)
    }

    @Test func severalCanBeArmedAtOnce() {
        var state = DesktopModifierState()
        state.toggle(.cmd)
        state.toggle(.ctrl)
        #expect(state.ctrl && state.cmd && !state.opt)
        #expect(state.consume() == [.ctrl, .cmd])
    }

    @Test func tappingAnArmedKeyDisarmsIt() {
        var state = DesktopModifierState()
        state.toggle(.opt)
        state.toggle(.opt)
        #expect(!state.opt)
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
