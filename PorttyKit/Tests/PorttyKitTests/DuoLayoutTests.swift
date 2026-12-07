import CoreGraphics
import Testing
@testable import PorttyKit

@Suite("DuoLayoutTests")
struct DuoLayoutTests {
    @Test func regionKeepsItsFieldsAndActiveFlagMatters() {
        let frame = CGRect(x: 0, y: 321, width: 669, height: 40)
        let active = DuoRegion(kind: .division, frame: frame, isActive: true)
        #expect(active.kind == .division)
        #expect(active.frame == frame)
        #expect(active.isActive)
        #expect(active != DuoRegion(kind: .division, frame: frame, isActive: false))
    }
}
