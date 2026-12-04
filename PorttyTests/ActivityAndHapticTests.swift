import Foundation
import PorttyKit
import SwiftTerm
import Testing
import UIKit
@testable import Portty

/// Plan 04-03: activity banners (QUICK-04) and haptics (QUICK-05) for terminals.
@MainActor
@Suite("ActivityAndHapticTests")
struct ActivityAndHapticTests {
    private static let host = try! MacHost("mac.example.invalid")

    /// A center that is always in the foreground, on a clock the test moves.
    private final class TestClock {
        var now = ContinuousClock.now
    }

    private static func center(_ clock: TestClock = TestClock(), foreground: Bool = true) -> ActivityCenter {
        ActivityCenter(isForeground: { foreground }, now: { clock.now })
    }

    private static func model(
        _ center: ActivityCenter = center(), haptics: any HapticSink = RecordingHaptics(), sessionID: String = "s1"
    ) -> TerminalSessionModel {
        let route = SessionRoute(host: host, sessionID: sessionID, sessionName: "build")
        return TerminalSessionModel(route: route, backend: ScriptedMacBackend(script: .demo), activity: center, haptics: haptics)
    }

    final class RecordingHaptics: HapticSink {
        enum Kind { case impact, selection, success, warning }
        var requests: [Kind] = []
        func impact() { requests.append(.impact) }
        func selection() { requests.append(.selection) }
        func success() { requests.append(.success) }
        func warning() { requests.append(.warning) }
    }

    private static func keyBar(_ model: TerminalSessionModel) throws -> KeyBar {
        try #require(model.terminalView.inputAccessoryView as? KeyBar)
    }

    private static func ref(_ id: String) -> SurfaceRef { SurfaceRef(host: host, kind: .session(id: id)) }

    // MARK: Activity

    @Test func programMessagePostsTheSanitisedText() {
        let center = Self.center()
        let model = Self.model(center)
        model.handleOSC9(Array("Build\u{1B} finished\u{202E}".utf8))
        #expect(center.current?.kind == .message("Build finished"))
        #expect(center.current?.sessionName == "build")
        #expect(center.current?.surface == model.surface)
    }

    @Test func emptyAndSubCommandPayloadsPostNothing() {
        let center = Self.center()
        let model = Self.model(center)
        model.handleOSC9(Array("\u{07}\u{200B} ".utf8))
        model.handleOSC9(Array("2;foo".utf8))
        #expect(center.current == nil)
    }

    @Test func progressPostsOnStateChangesNeverPerPercent() throws {
        let center = Self.center()
        let model = Self.model(center)
        model.handleOSC9(Array("4;1;10".utf8))
        #expect(center.current?.kind == .progressStarted)
        center.dismiss(id: try #require(center.current).id)
        model.handleOSC9(Array("4;1;20".utf8))
        model.handleOSC9(Array("4;1;30".utf8))
        #expect(center.current == nil)
        model.handleOSC9(Array("4;1;100".utf8))
        #expect(center.current?.kind == .progressComplete)
        center.dismiss(id: try #require(center.current).id)
        model.handleOSC9(Array("4;0".utf8))
        #expect(center.current == nil)
    }

    @Test func bellsCoalescePerSessionAndANewerBannerReplaces() throws {
        let clock = TestClock()
        let center = Self.center(clock)
        center.post(surface: Self.ref("a"), sessionName: "a", kind: .bell)
        let first = try #require(center.current)
        center.dismiss(id: first.id)
        clock.now = clock.now.advanced(by: .seconds(1))
        center.post(surface: Self.ref("a"), sessionName: "a", kind: .bell)
        #expect(center.current == nil)
        center.post(surface: Self.ref("b"), sessionName: "b", kind: .bell)
        #expect(center.current?.sessionName == "b")
        center.post(surface: Self.ref("a"), sessionName: "a", kind: .message("hi"))
        #expect(center.current?.kind == .message("hi"))
        clock.now = clock.now.advanced(by: .seconds(4))
        center.post(surface: Self.ref("a"), sessionName: "a", kind: .bell)
        #expect(center.current?.kind == .bell)
    }

    @Test func backgroundPostsNothing() {
        let center = Self.center(foreground: false)
        center.post(surface: Self.ref("a"), sessionName: "a", kind: .bell)
        #expect(center.current == nil)
    }

    @Test func bellPostsOnlyOnceLiveAndPastTheReplayGrace() async throws {
        let center = Self.center()
        let model = Self.model(center)
        model.bell(source: model.terminalView)
        #expect(center.current == nil)
        model.handle(.state(.open))
        model.bell(source: model.terminalView)
        #expect(center.current == nil)
        try await Task.sleep(for: TerminalSessionModel.replayGrace + .milliseconds(100))
        model.bell(source: model.terminalView)
        #expect(center.current?.kind == .bell)
        #expect(center.current?.surface == model.surface)
    }

    @Test func tappingABannerForAnotherSessionOpensItHere() throws {
        let center = Self.center()
        let workspace = WorkspaceModel(directory: HostDirectory { _ in ScriptedMacBackend(script: .demo) }, surface: Self.ref("a"))
        defer { workspace.close() }
        center.post(surface: Self.ref("a"), sessionName: "a", kind: .bell)
        center.activate(try #require(center.current), in: workspace)
        #expect(center.current == nil)
        #expect(workspace.surface == Self.ref("a"))
        center.post(surface: Self.ref("b"), sessionName: "b", kind: .message("done"))
        center.activate(try #require(center.current), in: workspace)
        #expect(center.current == nil)
        #expect(workspace.surface == Self.ref("b"))
    }

    // MARK: Haptics

    @Test func keyBarPressesGiveImpactAndModifiersGiveSelection() throws {
        let haptics = RecordingHaptics()
        let model = Self.model(haptics: haptics)
        let bar = try Self.keyBar(model)
        try #require(bar.button(for: .escape)).sendActions(for: .touchUpInside)
        try #require(bar.button(for: .up)).sendActions(for: .touchUpInside)
        bar.hideButton.sendActions(for: .touchUpInside)
        #expect(haptics.requests == [.impact, .impact, .impact])
        haptics.requests = []
        for key in [KeyBarKey.ctrl, .ctrl, .opt, .shift] {
            try #require(bar.button(for: key)).sendActions(for: .touchUpInside)
        }
        #expect(haptics.requests == [.selection, .selection, .selection, .selection])
    }

    @Test func recoveryAfterTheBannerGivesSuccessOnce() {
        let haptics = RecordingHaptics()
        let model = Self.model(haptics: haptics)
        model.handle(.state(.open))
        model.handle(.state(.reconnecting(attempt: 1)))
        #expect(haptics.requests.isEmpty)
        model.handle(.bannerVisible(true))
        model.handle(.state(.open))
        model.handle(.state(.open))
        #expect(haptics.requests == [.success])
    }

    @Test func finalStateGivesWarning() {
        let haptics = RecordingHaptics()
        let model = Self.model(haptics: haptics)
        model.handle(.state(.final(.sessionEnded)))
        #expect(haptics.requests == [.warning])
    }

    @Test func noHapticForHardwareKeysBellsOrAttempts() {
        let haptics = RecordingHaptics()
        let model = Self.model(haptics: haptics)
        model.handle(.state(.open))
        model.send(source: model.terminalView, data: ArraySlice([0x61]))
        model.bell(source: model.terminalView)
        for attempt in 1...3 { model.handle(.state(.reconnecting(attempt: attempt))) }
        #expect(haptics.requests.isEmpty)
    }
}
