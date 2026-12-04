import Foundation
import Testing
@testable import PorttyKit

@Suite("ScriptedMacBackendTests")
struct ScriptedMacBackendTests {
    private let backend = ScriptedMacBackend(script: .demo)

    // MARK: Probe and mint

    @Test func probeReturnsDemoSession() async throws {
        let probe = try await backend.probe()
        #expect(probe.desktopAlways)
        #expect(probe.sessions == [SessionMeta(id: "demo", name: "demo", status: "running", url: "https://demo.invalid:7444/sessions/demo")])
    }

    @Test func mintReturnsScriptedCapabilities() async throws {
        #expect(try await backend.mintSessionCap(sessionID: "demo").token == "SCRIPTED-SESSION-CAP-7f3a")
        #expect(try await backend.mintDesktopCap().token == "SCRIPTED-DESKTOP-CAP-91c2")
    }

    @Test func mintUnknownSessionIsNotShared() async {
        await #expect(throws: MacBackendError.notShared) {
            try await backend.mintSessionCap(sessionID: "missing")
        }
    }

    @Test func capabilityDescriptionHidesToken() async throws {
        let cap = try await backend.mintSessionCap(sessionID: "demo")
        #expect(!String(describing: cap).contains(cap.token))
        #expect(!String(reflecting: cap).contains(cap.token))
    }

    @Test func probeDelayIsCancellable() async {
        var script = MacScript.demo
        script.probeDelay = .seconds(5)
        let slow = ScriptedMacBackend(script: script)
        let task = Task { try await slow.probe() }
        let start = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(start.duration(to: .now) < .seconds(1))
    }

    // MARK: Session info and font

    @Test func sessionInfoDefaultsToWritableFromTheProbeSession() async throws {
        let cap = try await backend.mintSessionCap(sessionID: "demo")
        let info = try await backend.sessionInfo(sessionID: "demo", cap: cap)
        #expect(info.id == "demo")
        #expect(info.name == "demo")
        #expect(info.perms == "read,write")
        #expect(!info.isReadOnly)
    }

    @Test func sessionInfoUsesTheScriptedValue() async throws {
        var script = MacScript.demo
        script.sessionInfo = ["demo": SessionInfo(id: "demo", name: "demo", status: "running", hostname: "mac", perms: "read")]
        let custom = ScriptedMacBackend(script: script)
        let info = try await custom.sessionInfo(sessionID: "demo", cap: Capability(token: "SCRIPTED-SESSION-CAP-7f3a"))
        #expect(info.isReadOnly)
    }

    @Test func sessionInfoUnknownSessionIsNotSharedAndWrongCapIsRefused() async {
        await #expect(throws: MacBackendError.notShared) {
            try await backend.sessionInfo(sessionID: "missing", cap: Capability(token: "SCRIPTED-SESSION-CAP-7f3a"))
        }
        await #expect(throws: MacBackendError.handshakeRefused(status: 403, porttyMarker: true)) {
            try await backend.sessionInfo(sessionID: "demo", cap: Capability(token: "nope"))
        }
    }

    @Test func pluginConfigIsNilByDefaultAndScriptable() async throws {
        let cap = try await backend.mintSessionCap(sessionID: "demo")
        #expect(try await backend.pluginConfig(cap: cap) == nil)
        var script = MacScript.demo
        script.terminalFont = TerminalFont(family: "MesloLGS NF", size: 13)
        let custom = ScriptedMacBackend(script: script)
        #expect(try await custom.pluginConfig(cap: cap) == TerminalFont(family: "MesloLGS NF", size: 13))
    }

    @Test func demoScriptStillReplaysUnchanged() async throws {
        let cap = try await backend.mintSessionCap(sessionID: "demo")
        let connection = try await backend.openTerminal(sessionID: "demo", cap: cap, resume: nil)
        var events = connection.events.makeAsyncIterator()
        #expect(try await next(&events) == .message(.binary(Data([0x02, 0x00, 0x50, 0x00, 0x18]))))
        await connection.close()
    }

    @Test func sendAfterCloseIsConnectionLost() async throws {
        let cap = try await backend.mintSessionCap(sessionID: "demo")
        let connection = try await backend.openTerminal(sessionID: "demo", cap: cap, resume: nil)
        await connection.close()
        await #expect(throws: MacBackendError.unreachable(.connectionLost)) {
            try await connection.send(.binary(Data([0x12])))
        }
    }

    // MARK: Terminal

    private func next(_ iterator: inout AsyncThrowingStream<WireEvent, Error>.Iterator) async throws -> WireEvent {
        try #require(try await iterator.next())
    }

    @Test func respondAnswersEachMessageAndNilFailsTheStream() async throws {
        let script = MacScript(
            probe: MacProbe(sessions: [], desktopAlways: false), sessionCaps: ["s": "cap"], desktopCap: nil,
            terminal: [
                .respond("echo", { message in
                    guard case .binary(let data) = message, data.first == 0x10 else { return nil }
                    return [.binary(Data([0x04])), .binary(Data([0x01]) + data.dropFirst())]
                }),
                .respond("refuses", { _ in nil }),
            ],
            desktop: [])
        let connection = try await ScriptedMacBackend(script: script).openTerminal(sessionID: "s", cap: Capability(token: "cap"), resume: nil)
        var events = connection.events.makeAsyncIterator()
        try await connection.send(.binary(Data([0x10, 0x61])))
        #expect(try await next(&events) == .message(.binary(Data([0x04]))))
        #expect(try await next(&events) == .message(.binary(Data([0x01, 0x61]))))
        try await connection.send(.binary(Data([0x12])))
        await #expect(throws: ScriptError.unexpectedClientMessage("refuses")) { try await events.next() }
    }

    @Test func terminalReplaysJoinSequenceThenAnswersPings() async throws {
        let cap = try await backend.mintSessionCap(sessionID: "demo")
        let connection = try await backend.openTerminal(sessionID: "demo", cap: cap, resume: nil)
        var events = connection.events.makeAsyncIterator()

        #expect(try await next(&events) == .message(.binary(Data([0x02, 0x00, 0x50, 0x00, 0x18]))))
        #expect(try await next(&events) == .message(.binary(Data([0x20]) + Data(#"{"replay":"full"}"#.utf8))))
        #expect(try await next(&events) == .message(.binary(Data([0x01]) + Data("demo$ ".utf8))))
        #expect(try await next(&events) == .message(.binary(Data([0x20]) + Data(#"{"offset":7}"#.utf8))))

        for _ in 0..<2 {
            try await connection.send(.binary(Data([0x12])))
            #expect(try await next(&events) == .message(.binary(Data([0x04]))))
        }

        await connection.close()
        #expect(try await next(&events) == .closed(code: 1000, reason: ""))
        #expect(try await events.next() == nil)
    }

    @Test func terminalRejectsUnexpectedClientFrame() async throws {
        let cap = try await backend.mintSessionCap(sessionID: "demo")
        let connection = try await backend.openTerminal(sessionID: "demo", cap: cap, resume: nil)
        var events = connection.events.makeAsyncIterator()
        for _ in 0..<4 { _ = try await next(&events) }

        try await connection.send(.binary(Data([0x01, 0x00, 0x50, 0x00, 0x18])))
        await #expect(throws: ScriptError.unexpectedClientMessage("ping")) {
            _ = try await events.next()
        }
    }

    @Test func terminalRefusesWrongCapability() async {
        await #expect(throws: MacBackendError.self) {
            _ = try await backend.openTerminal(sessionID: "demo", cap: Capability(token: "nope"), resume: nil)
        }
    }

    // MARK: Desktop

    @Test func desktopAnswersHello() async throws {
        let cap = try await backend.mintDesktopCap()
        let connection = try await backend.openDesktopSignal(cap: cap)
        var events = connection.events.makeAsyncIterator()

        try await connection.send(.text(#"{"type":"hello","v":1}"#))
        let hello = #"{"type":"hello","v":1,"viewer":"0123456789abcdef","caps":{"video":1,"input":1},"rights":{"control":true,"clipboard":true,"surface":true},"version":"scripted"}"#
        #expect(try await next(&events) == .message(.text(hello)))
    }

    @Test func desktopRejectsWrongHello() async throws {
        let cap = try await backend.mintDesktopCap()
        let connection = try await backend.openDesktopSignal(cap: cap)
        var events = connection.events.makeAsyncIterator()

        try await connection.send(.text(#"{"type":"hello","v":2}"#))
        await #expect(throws: ScriptError.unexpectedClientMessage("hello")) {
            _ = try await events.next()
        }
    }

    // MARK: Custom scripts

    @Test func closeStepFinishesWithCode() async throws {
        var script = MacScript.demo
        script.terminal = [.server(.text("bye")), .close(code: 4001, reason: "gone")]
        let custom = ScriptedMacBackend(script: script)
        let connection = try await custom.openTerminal(sessionID: "demo", cap: Capability(token: "SCRIPTED-SESSION-CAP-7f3a"), resume: 5)
        var events = connection.events.makeAsyncIterator()
        #expect(try await next(&events) == .message(.text("bye")))
        #expect(try await next(&events) == .closed(code: 4001, reason: "gone"))
        #expect(try await events.next() == nil)
    }
}
