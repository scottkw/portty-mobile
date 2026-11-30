import Foundation
import Testing
@testable import PorttyKit

@Suite("MacScriptJSONLTests")
struct MacScriptJSONLTests {
    private let jsonl = """
        {"scenario":"a","dir":"server","t":1,"hex":"0200500018"}
        {"scenario":"a","dir":"client","t":2,"hex":"12"}

        {"scenario":"a","dir":"server","t":3,"hex":"04"}
        {"scenario":"b","dir":"server","t":1,"hex":"01ff"}
        {"scenario":"a","dir":"client","t":0,"resume":42}
        {"scenario":"a","dir":"server","t":9,"close":1000,"reason":"share stopped"}
        """

    @Test func stepsFollowTheScenarioAndSkipMarkersAndBlankLines() throws {
        let steps = try MacScript.terminalSteps(jsonl: jsonl, scenario: "a")
        #expect(steps.count == 4)
        guard case .server(.binary(let grid)) = steps[0] else { Issue.record("step 0 is not a server frame"); return }
        #expect(grid == Data([0x02, 0x00, 0x50, 0x00, 0x18]))
        guard case .expectClient(let label, let matches) = steps[1] else { Issue.record("step 1 is not expectClient"); return }
        #expect(label == "a line 2")
        #expect(matches(.binary(Data([0x12]))))
        #expect(!matches(.binary(Data([0x13]))))
        guard case .close(let code, let reason) = steps[3] else { Issue.record("step 3 is not a close"); return }
        #expect(code == 1000 && reason == "share stopped")
    }

    @Test func desktopTextLinesBecomeTextSteps() throws {
        let line = #"{"scenario":"d","dir":"server","t":1,"text":"{\"type\":\"hello\"}"}"#
        let steps = try MacScript.desktopSteps(jsonl: line, scenario: "d")
        guard case .server(.text(let text)) = steps[0] else { Issue.record("not a text step"); return }
        #expect(text == #"{"type":"hello"}"#)
    }

    @Test(arguments: [
        #"{"scenario":"a","dir":"server","t":1,"hex":"zz"}"#,
        #"{"scenario":"a","dir":"server","t":1,"hex":"abc"}"#,
        #"{"scenario":"a","dir":"server","t":1,"hex":"+f"}"#,
        #"{"scenario":"a","dir":"server","t":1,"hex":"-0"}"#,
        #"{"scenario":"a","dir":"mac","t":1,"hex":"01"}"#,
        #"{"scenario":"a","dir":"server","t":1}"#,
        #"{"scenario":"a","dir":"server","t":1,"hex":"01","text":"x"}"#,
        #"{"scenario":"a","dir":"client","t":1,"close":1000,"reason":"x"}"#,
        "not json",
    ])
    func malformedLinesThrow(line: String) {
        #expect(throws: MacScript.JSONLError.self) { try MacScript.terminalSteps(jsonl: line, scenario: "a") }
    }

    @Test func unknownScenarioThrows() {
        #expect(throws: MacScript.JSONLError.unknownScenario("cold-joinn")) {
            try MacScript.terminalSteps(jsonl: jsonl, scenario: "cold-joinn")
        }
    }

    @Test func malformedLineInAnotherScenarioStillThrows() {
        let bad = #"{"scenario":"b","dir":"server","t":1,"hex":"zz"}"#
        #expect(throws: MacScript.JSONLError.self) { try MacScript.terminalSteps(jsonl: bad, scenario: "a") }
    }

    @Test func scriptedBackendReplaysRecordedFramesAndWaitsForTheRecordedClientFrame() async throws {
        let script = MacScript(
            probe: MacProbe(sessions: [], desktopAlways: false), sessionCaps: ["s": "cap"], desktopCap: nil,
            terminal: try MacScript.terminalSteps(jsonl: jsonl, scenario: "a"), desktop: [])
        let backend = ScriptedMacBackend(script: script)
        let connection = try await backend.openTerminal(sessionID: "s", cap: Capability(token: "cap"), resume: nil)
        var events = connection.events.makeAsyncIterator()
        #expect(try await events.next() == .message(.binary(Data([0x02, 0x00, 0x50, 0x00, 0x18]))))
        try await connection.send(.binary(Data([0x12])))
        #expect(try await events.next() == .message(.binary(Data([0x04]))))
        #expect(try await events.next() == .closed(code: 1000, reason: "share stopped"))
    }
}
