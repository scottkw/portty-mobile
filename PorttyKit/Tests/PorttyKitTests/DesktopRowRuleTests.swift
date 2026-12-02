import Testing
@testable import PorttyKit

@Suite("DesktopRowRuleTests")
struct DesktopRowRuleTests {
    @Test(arguments: HostState.allCases, [true, false])
    func everyStateWithBothDesktopValues(state: HostState, desktopAlways: Bool) {
        let expected = desktopAlways && (state == .ready || state == .nothingShared)
        #expect(DesktopRowRule.isVisible(resolvedState: state, desktopAlways: desktopAlways) == expected)
    }

    @Test(arguments: [true, false])
    func checkingNeverShowsTheRow(desktopAlways: Bool) {
        #expect(!DesktopRowRule.isVisible(resolvedState: nil, desktopAlways: desktopAlways))
    }
}
