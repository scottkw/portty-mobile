import Foundation
import PorttyKit
import SwiftTerm
import Synchronization
import Testing
import UIKit
@testable import Portty

/// Records every message the app sends on a terminal connection, then forwards it.
final class SentRecorder: Sendable {
    private let store = Mutex<[WireMessage]>([])
    private let resumeStore = Mutex<[UInt64?]>([])
    var messages: [WireMessage] { store.withLock { $0 } }
    /// The `resume` offset of every terminal dial, in order.
    var resumes: [UInt64?] { resumeStore.withLock { $0 } }
    func record(_ message: WireMessage) { store.withLock { $0.append(message) } }
    func recordResume(_ resume: UInt64?) { resumeStore.withLock { $0.append(resume) } }

    /// Frames whose first byte is `type`.
    func binaryFrames(startingWith type: UInt8) -> [Data] {
        messages.compactMap { message in
            guard case .binary(let data) = message, data.first == type else { return nil }
            return data
        }
    }
}

struct RecordingBackend: MacBackend {
    let inner: any MacBackend
    let recorder: SentRecorder
    var failsPluginConfig = false

    func probe() async throws -> MacProbe { try await inner.probe() }
    func mintSessionCap(sessionID: String) async throws -> Capability { try await inner.mintSessionCap(sessionID: sessionID) }
    func mintDesktopCap() async throws -> Capability { try await inner.mintDesktopCap() }
    func openDesktopSignal(cap: Capability) async throws -> any WireConnection { try await inner.openDesktopSignal(cap: cap) }

    // Forwarded, or the protocol's throwing defaults would fail every connect for the wrong reason.
    func sessionInfo(sessionID: String, cap: Capability) async throws -> SessionInfo {
        try await inner.sessionInfo(sessionID: sessionID, cap: cap)
    }

    func pluginConfig(cap: Capability) async throws -> TerminalFont? {
        if failsPluginConfig { throw MacBackendError.unreachable(.timeout) }
        return try await inner.pluginConfig(cap: cap)
    }

    func openTerminal(sessionID: String, cap: Capability, resume: UInt64?) async throws -> any WireConnection {
        recorder.recordResume(resume)
        return RecordingConnection(inner: try await inner.openTerminal(sessionID: sessionID, cap: cap, resume: resume), recorder: recorder)
    }
}

private struct RecordingConnection: WireConnection {
    let inner: any WireConnection
    let recorder: SentRecorder

    var events: AsyncThrowingStream<WireEvent, Error> { inner.events }
    func send(_ message: WireMessage) async throws {
        recorder.record(message)
        try await inner.send(message)
    }
    func close() async { await inner.close() }
}

@MainActor
@Suite("HostToTerminalTests")
struct HostToTerminalTests {
    private static let macName = "Mac.Example.Invalid."

    private static func meta(_ json: String) -> ScriptStep { .server(.binary(Data([0x20]) + Data(json.utf8))) }
    private static func output(_ text: String) -> ScriptStep { .server(.binary(Data([0x01]) + Data(text.utf8))) }

    private static func session(_ id: String, _ name: String) -> SessionMeta {
        SessionMeta(id: id, name: name, status: "running", url: "https://mac.example.invalid:7444/sessions/\(id)")
    }

    private static func script(sessions: [SessionMeta], terminal: [ScriptStep] = []) -> MacScript {
        MacScript(
            probe: MacProbe(sessions: sessions, desktopAlways: false),
            sessionCaps: Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, "CAP") }),
            desktopCap: nil,
            terminal: terminal,
            desktop: []
        )
    }

    /// The screen of a Mac running `demo$ ` at 80x24, waiting for one typed `l`.
    private static var typedScript: MacScript {
        script(sessions: [session("s1", "build")], terminal: [
            .server(.binary(Data([0x02, 0x00, 0x50, 0x00, 0x18]))),
            meta(#"{"replay":"full"}"#),
            output("demo$ "),
            meta(#"{"offset":7}"#),
            .expectClient("typed l", { $0 == .binary(Data([0x10, 0x6C])) }),
            output("l"),
        ])
    }

    private static func directory(_ script: MacScript, recorder: SentRecorder) -> HostDirectory {
        HostDirectory { _ in RecordingBackend(inner: ScriptedMacBackend(script: script), recorder: recorder) }
    }

    /// Polls on the main actor until `condition` holds or `timeout` passes.
    /// Polls until `condition` holds. The deadline only bounds a failure: the full parallel run shares one main actor,
    /// so a state change can take several seconds to land (5 s timed out there).
    private func wait(_ timeout: Duration = .seconds(60), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    private func firstRow(_ model: TerminalSessionModel) -> String {
        model.terminalView.visibleRowsText(0..<1).first ?? ""
    }

    @Test func typedMacOpensSessionEndToEnd() async throws {
        let recorder = SentRecorder()
        let directory = Self.directory(Self.typedScript, recorder: recorder)
        try directory.addTyped(Self.macName)
        await directory.refresh()

        let entry = try #require(directory.entries.first)
        #expect(entry.phase == .resolved(.ready))
        #expect(entry.sessions.map(\.name) == ["build"])

        let model = TerminalSessionModel(
            route: SessionRoute(host: entry.host, sessionID: "s1", sessionName: "build"),
            backend: directory.backend(for: entry.host)
        )
        let run = Task { await model.run() }
        defer { run.cancel() }
        #expect(await wait { model.status == .live })
        #expect(await wait { firstRow(model).hasPrefix("demo$ ") })

        let grid = model.terminalView.terminalDimensions
        #expect(grid.cols == 80 && grid.rows == 24)
        let cell = model.container.cellSize
        #expect(abs(model.terminalView.frame.width - (80 * cell.width + 1)) < 0.5)

        model.terminalView.send(txt: "l")
        #expect(await wait { firstRow(model).hasPrefix("demo$ l") })
        #expect(recorder.binaryFrames(startingWith: 0x11).isEmpty)
        await model.stop()
    }

    @Test func pinchClaimsOnceAndRotationNeverSendsResize() async throws {
        let isClaim: @Sendable (WireMessage) -> Bool = { message in
            guard case .binary(let data) = message else { return false }
            return data.count == 6 && data[0] == 0x11 && data[5] == 0x01
        }
        let script = Self.script(sessions: [Self.session("s1", "build")], terminal: [
            .server(.binary(Data([0x02, 0x00, 0x50, 0x00, 0x18]))),
            Self.meta(#"{"replay":"full"}"#),
            Self.output("demo$ "),
            Self.meta(#"{"offset":7}"#),
            .expectClient("claim", isClaim),
        ])
        let recorder = SentRecorder()
        let backend = RecordingBackend(inner: ScriptedMacBackend(script: script), recorder: recorder)
        let host = try MacHost("mac.example.invalid")
        // A defaults database of its own: pinchEnded stores 20 pt, and a stored 20 would make the next run's pinch a no-op.
        let defaults = UserDefaults(suiteName: "HostToTerminalTests.\(UUID().uuidString)")!
        let model = TerminalSessionModel(
            route: SessionRoute(host: host, sessionID: "s1", sessionName: "build"), backend: backend, defaults: defaults)
        let run = Task { await model.run() }
        defer { run.cancel() }
        #expect(await wait { model.status == .live })
        let hostGrid = GridSize(cols: 80, rows: 24)
        #expect(model.hostGrid == hostGrid)

        // Rotation and the keyboard only move the viewport.
        let container = model.container
        container.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        container.layoutIfNeeded()
        container.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
        container.layoutIfNeeded()
        container.keyboardWillShow()
        container.layoutIfNeeded()
        #expect(model.terminalView.terminalDimensions.cols == 80 && model.terminalView.terminalDimensions.rows == 24)
        #expect(recorder.binaryFrames(startingWith: 0x11).isEmpty)

        // A pinch that ends at 20 pt claims exactly once, with this screen's fit at the new cell size.
        container.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        container.layoutIfNeeded()
        model.pinchEnded(fontSize: 20)
        #expect(model.fontSize == 20)
        let viewport = container.viewportSize
        let fit = FitMaths.fit(viewportWidth: viewport.width, viewportHeight: viewport.height, cell: container.cellSize)
        #expect(fit.cols < 80)
        #expect(await wait { recorder.binaryFrames(startingWith: 0x11).count == 1 })
        try await Task.sleep(for: .milliseconds(100))
        let claims = recorder.binaryFrames(startingWith: 0x11)
        #expect(claims == [ClientFrame.claimResize(cols: UInt16(fit.cols), rows: UInt16(fit.rows))])
        // The emulator stays at the Mac's grid until the Mac echoes a new one.
        let dimensions = model.terminalView.terminalDimensions
        #expect(dimensions.cols == 80 && dimensions.rows == 24)
        #expect(model.status == .live)
        #expect(model.pinchHUD == "\(fit.cols) × \(fit.rows)")
        await model.stop()
    }

    @Test func typedNameValidation() throws {
        let directory = Self.directory(Self.script(sessions: []), recorder: SentRecorder())
        #expect(throws: TypedHostError.empty) { try directory.addTyped("") }
        #expect(throws: TypedHostError.empty) { try directory.addTyped("   ") }
        #expect(throws: TypedHostError.invalid) { try directory.addTyped("nodot") }
        try directory.addTyped(Self.macName)
        #expect(throws: TypedHostError.duplicate) { try directory.addTyped("mac.example.invalid") }
        #expect(directory.entries.count == 1)
    }

    @Test func zeroSessionsAndDuplicateNames() async throws {
        let empty = Self.directory(Self.script(sessions: []), recorder: SentRecorder())
        try empty.addTyped("empty.example.invalid")
        await empty.refresh()
        let none = try #require(empty.entries.first)
        #expect(none.phase == .resolved(.nothingShared))
        #expect(none.sessions.isEmpty)

        let twins = Self.directory(
            Self.script(sessions: [Self.session("a", "x"), Self.session("b", "x")]), recorder: SentRecorder())
        try twins.addTyped("twins.example.invalid")
        await twins.refresh()
        let both = try #require(twins.entries.first)
        #expect(both.phase == .resolved(.ready))
        #expect(both.sessions.map(\.id) == ["a", "b"])
    }

    /// Runs only against a real Mac: set PORTTY_TEST_HOST to its MagicDNS name. Never types into the session.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PORTTY_TEST_HOST"] != nil))
    func liveTypedMacOpensSharedSession() async throws {
        let host = try #require(ProcessInfo.processInfo.environment["PORTTY_TEST_HOST"])
        let recorder = SentRecorder()
        let directory = HostDirectory.live()
        try directory.addTyped(host)
        await directory.refresh()
        let entry = try #require(directory.entries.first)
        #expect(entry.phase == .resolved(.ready))
        let shared = try #require(entry.sessions.first { $0.name == "portty-mobile-spike" })
        let model = TerminalSessionModel(
            route: SessionRoute(host: entry.host, sessionID: shared.id, sessionName: shared.name),
            backend: RecordingBackend(inner: directory.backend(for: entry.host), recorder: recorder)
        )
        let run = Task { await model.run() }
        defer { run.cancel() }
        #expect(await wait { model.status == .live })
        #expect(model.hostGrid != nil)
        #expect(recorder.binaryFrames(startingWith: 0x11).isEmpty)
        await model.stop()
    }
}
