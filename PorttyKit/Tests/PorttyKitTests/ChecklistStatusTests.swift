import Foundation
import Testing
@testable import PorttyKit

@Suite("ChecklistStatusTests")
struct ChecklistStatusTests {
    private func mac(_ state: HostState?, name: String = "studio", checking: Bool = false, sessions: Int = 0,
                     desktop: Bool = false, seen: Bool = false) -> MacAnswer {
        MacAnswer(displayName: name, state: state, isChecking: checking, sessionCount: sessions, desktopAlways: desktop,
                  seenPortty: seen)
    }

    private static let unchecked: [ChecklistItemStatus] = [.notCheckedYet, .notCheckedYet, .notCheckedYet]

    @Test(arguments: [true, false])
    func rowOneIsTheInterfaceAndNeverUnknown(up: Bool) {
        for answers in [[], [mac(nil, checking: true)], [mac(.ready, sessions: 1, seen: true)]] {
            let first = ChecklistStatus.rows(tailscaleUp: up, answers: answers)[0]
            #expect(first == (up ? .done(mac: nil, sessions: nil) : .needsAttention(mac: nil)))
        }
    }

    @Test func noAnswersLeavesStepsTwoToFourNotChecked() {
        #expect(Array(ChecklistStatus.rows(tailscaleUp: true, answers: []).dropFirst()) == Self.unchecked)
    }

    @Test func aProbeInFlightWithNothingDecidedIsChecking() {
        let rows = ChecklistStatus.rows(tailscaleUp: true, answers: [mac(nil, checking: true), mac(.unreachable, name: "mini")])
        #expect(Array(rows.dropFirst()) == [.checking, .checking, .checking])
    }

    @Test(arguments: [(1, "1 session"), (3, "3 sessions")])
    func aReadyMacDoesStepsTwoToFour(sessions: Int, _: String) {
        let rows = ChecklistStatus.rows(tailscaleUp: true, answers: [mac(.ready, sessions: sessions, seen: true)])
        #expect(Array(rows.dropFirst()) == [.done(mac: "studio", sessions: nil), .done(mac: "studio", sessions: nil),
                                            .done(mac: "studio", sessions: sessions)])
    }

    @Test func otherAccountNeedsAttentionOnStepTwoOnly() {
        let rows = ChecklistStatus.rows(tailscaleUp: true, answers: [mac(.otherAccount, seen: true)])
        #expect(Array(rows.dropFirst()) == [.needsAttention(mac: "studio"), .notCheckedYet, .notCheckedYet])
    }

    @Test func notPorttyNeedsAttentionOnStepThree() {
        let rows = ChecklistStatus.rows(tailscaleUp: true, answers: [mac(.notRunningPortty)])
        #expect(rows[2] == .needsAttention(mac: "studio"))
        #expect(rows[1] == .notCheckedYet)
        #expect(rows[3] == .notCheckedYet)
    }

    @Test func nothingSharedOnAPorttyMacIsPartial() {
        let rows = ChecklistStatus.rows(tailscaleUp: true, answers: [mac(.nothingShared, seen: true)])
        #expect(Array(rows.dropFirst()) == [.done(mac: "studio", sessions: nil), .done(mac: "studio", sessions: nil),
                                            .needsAttention(mac: "studio")])
    }

    @Test func aRefusalFromAMacNeverSeenAsPorttyDecidesNothing() {
        let rows = ChecklistStatus.rows(tailscaleUp: true, answers: [mac(.nothingShared)])
        #expect(Array(rows.dropFirst()) == Self.unchecked)
    }

    @Test func desktopOnlyMacDoesStepFourWithTheDesktopCopy() {
        let rows = ChecklistStatus.rows(tailscaleUp: true, answers: [mac(.nothingShared, desktop: true, seen: true)])
        #expect(Array(rows.dropFirst()) == [.done(mac: "studio", sessions: nil), .done(mac: "studio", sessions: nil),
                                            .done(mac: "studio", sessions: nil)])
    }

    @Test func theFirstMacInListOrderThatDecidesARowNamesIt() {
        let answers = [
            mac(.otherAccount, name: "attic", seen: true),
            mac(.nothingShared, name: "mini", seen: true),
            mac(.ready, name: "studio", sessions: 2, seen: true),
            mac(.ready, name: "zed", sessions: 5, seen: true),
        ]
        let rows = ChecklistStatus.rows(tailscaleUp: true, answers: answers)
        #expect(Array(rows.dropFirst()) == [.done(mac: "mini", sessions: nil), .done(mac: "mini", sessions: nil),
                                            .done(mac: "studio", sessions: 2)])
    }

    @Test func aDecidedRowIgnoresMacsStillChecking() {
        let rows = ChecklistStatus.rows(tailscaleUp: true, answers: [mac(nil, name: "attic", checking: true),
                                                                     mac(.otherAccount, name: "mini", seen: true)])
        #expect(rows[1] == .needsAttention(mac: "mini"))
        #expect(rows[2] == .checking)
    }

    @Test func anUnreachableMacAloneDecidesNothing() {
        for state in [HostState.unreachable, .tailscaleOff] {
            #expect(Array(ChecklistStatus.rows(tailscaleUp: true, answers: [mac(state)]).dropFirst()) == Self.unchecked)
        }
    }
}
