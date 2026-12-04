import Foundation
import PorttyKit
import Synchronization
import Testing
import UIKit
@testable import Portty

/// Records the order of backend calls, so a test can prove nothing (a probe) runs before the dial.
private final class CallLog: Sendable {
    private let store = Mutex<[String]>([])
    var calls: [String] { store.withLock { $0 } }
    func add(_ call: String) { store.withLock { $0.append(call) } }
}

private struct CallOrderBackend: MacBackend {
    let inner: any MacBackend
    let log: CallLog

    func probe() async throws -> MacProbe { log.add("probe"); return try await inner.probe() }
    func mintSessionCap(sessionID: String) async throws -> Capability {
        log.add("mint"); return try await inner.mintSessionCap(sessionID: sessionID)
    }
    func mintDesktopCap() async throws -> Capability { log.add("mint"); return try await inner.mintDesktopCap() }
    func openDesktopSignal(cap: Capability) async throws -> any WireConnection { try await inner.openDesktopSignal(cap: cap) }
    func sessionInfo(sessionID: String, cap: Capability) async throws -> SessionInfo {
        try await inner.sessionInfo(sessionID: sessionID, cap: cap)
    }
    func pluginConfig(cap: Capability) async throws -> TerminalFont? { try await inner.pluginConfig(cap: cap) }
    func openTerminal(sessionID: String, cap: Capability, resume: UInt64?) async throws -> any WireConnection {
        log.add("open"); return try await inner.openTerminal(sessionID: sessionID, cap: cap, resume: resume)
    }
}

/// Plan 04-07: the iPhone fast path (QUICK-01), launch timing and quick actions (QUICK-02).
@MainActor
@Suite("QuickCheckTests", .serialized)
struct QuickCheckTests {
    private static let host = try! MacHost("mac.example.invalid")
    private static func ref(_ id: String) -> SurfaceRef { SurfaceRef(host: host, kind: .session(id: id)) }

    private static func defaults() -> UserDefaults {
        let name = "QuickCheckTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private static func router(isPhone: Bool, defaults: UserDefaults = defaults()) -> AppRouter {
        AppRouter(defaults: defaults, isPhone: isPhone, timing: LaunchTiming(sink: { _ in }))
    }

    private func wait(_ timeout: Duration = .seconds(30), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    @Test func iPhoneLaunchSurfaceIsTheLastSurfaceUntilBackToMacs() {
        let defaults = Self.defaults()
        let router = Self.router(isPhone: true, defaults: defaults)
        #expect(router.launchSurface(windowID: UUID(), restored: nil) == nil)
        router.recordOpened(Self.ref("a"))
        // A fresh process reads the stored history; the scene's restored value is not used on iPhone.
        let relaunched = Self.router(isPhone: true, defaults: defaults)
        #expect(relaunched.launchSurface(windowID: UUID(), restored: Self.ref("b")) == Self.ref("a"))
        relaunched.recordReturnedToList()
        #expect(Self.router(isPhone: true, defaults: defaults).launchSurface(windowID: UUID(), restored: nil) == nil)
    }

    @Test func iPadWindowsRestoreThemselves() {
        let router = Self.router(isPhone: false)
        router.recordOpened(Self.ref("a"))
        #expect(router.launchSurface(windowID: UUID(), restored: nil) == nil)
        #expect(router.launchSurface(windowID: UUID(), restored: Self.ref("b")) == Self.ref("b"))
    }

    /// CONTEXT D-18: the window opens the last surface in init (compact path [ref], no push) and the dial is mint
    /// then open, with no probe in front of the first output.
    @Test func coldLaunchDialsWithoutProbe() async throws {
        let log = CallLog()
        let script = MacScript(
            probe: MacProbe(sessions: [SessionMeta(id: "a", name: "a", status: "running",
                                                   url: "https://mac.example.invalid:7444/sessions/a")], desktopAlways: false),
            sessionCaps: ["a": "CAP-A"],
            desktopCap: nil,
            terminal: [
                .server(.binary(Data([0x02, 0x00, 0x50, 0x00, 0x18]))),
                .server(.binary(Data([0x20]) + Data(#"{"replay":"full"}"#.utf8))),
                .server(.binary(Data([0x01]) + Data("mac$ ".utf8))),
                .server(.binary(Data([0x20]) + Data(#"{"offset":5}"#.utf8))),
            ] + (0..<50).flatMap { _ in [ScriptStep.expectClient("any", { _ in true }), .server(.binary(Data([0x04])))] },
            desktop: []
        )
        let directory = HostDirectory { _ in CallOrderBackend(inner: ScriptedMacBackend(script: script), log: log) }
        let defaults = Self.defaults()
        Self.router(isPhone: true, defaults: defaults).recordOpened(Self.ref("a"))

        let workspace = WorkspaceModel(directory: directory, router: Self.router(isPhone: true, defaults: defaults))
        #expect(workspace.surface == Self.ref("a"))
        #expect(workspace.compactPath == [Self.ref("a")])
        workspace.activate()
        let model = try #require(workspace.terminalModel(for: Self.ref("a")))
        #expect(await wait { model.hasRendered })
        #expect(Array(log.calls.prefix(2)) == ["mint", "open"])
        #expect(!log.calls.contains("probe"))
        workspace.close()
    }

    @Test func openAndBackToMacsUpdateTheHistory() {
        let defaults = Self.defaults()
        let router = Self.router(isPhone: true, defaults: defaults)
        let workspace = WorkspaceModel(directory: HostDirectory { _ in ScriptedMacBackend(script: .demo) }, router: router)
        workspace.open(Self.ref("a"))
        #expect(router.history.lastSurface == Self.ref("a"))
        workspace.clearSurface()
        #expect(router.history.lastSurface == nil)
        #expect(router.history.recents == [Self.ref("a")])
        workspace.close()
    }

    /// CONTEXT D-18, SEC-02: one line, digits, "ms" and the kind word only; once, and only after arm.
    @Test func launchTimingLogsDurationOnly() {
        var lines: [String] = []
        let timing = LaunchTiming(processStart: Date().addingTimeInterval(-1.5), sink: { lines.append($0) })
        timing.begin()
        timing.firstFrame(kind: "terminal")
        #expect(lines.isEmpty)
        timing.arm()
        timing.firstFrame(kind: "terminal")
        timing.firstFrame(kind: "terminal")
        #expect(lines.count == 1)
        #expect(lines.first?.wholeMatch(of: /launch to live \d+ ms terminal/) != nil)

        var none: [String] = []
        let listFirst = LaunchTiming(sink: { none.append($0) })
        listFirst.arm(false)
        listFirst.arm()
        listFirst.firstFrame(kind: "terminal")
        #expect(none.isEmpty)
    }

    @Test func processStartIsBeforeNow() {
        let start = LaunchTiming.processStartTime()
        #expect(start < Date())
        #expect(Date().timeIntervalSince(start) < 24 * 3600)
    }
}
