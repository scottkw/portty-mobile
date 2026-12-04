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

    private static func model(_ center: ActivityCenter, sessionID: String = "s1") -> TerminalSessionModel {
        let route = SessionRoute(host: host, sessionID: sessionID, sessionName: "build")
        return TerminalSessionModel(route: route, backend: ScriptedMacBackend(script: .demo), activity: center)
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
}
