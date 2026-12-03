import Foundation
import Testing
@testable import Portty

@MainActor
@Suite("DiagnosticsModelTests")
struct DiagnosticsModelTests {
    @Test func scriptedHostPassesS1WithoutNetwork() async {
        let model = DiagnosticsModel.scripted()
        await model.runAll()
        #expect(model.rows[0].status == .pass)
        #expect(model.rows[0].detail == "sessions=1 desktopAlways=true")
        #expect(!model.isRunning)
    }

    @Test func scriptedHostIsCaseInsensitive() async {
        let model = DiagnosticsModel(host: "Scripted")
        await model.runAll()
        #expect(model.rows[0].status == .pass)
    }

    @Test func emptyHostFailsS1AsInvalid() async {
        let model = DiagnosticsModel(host: "")
        await model.runAll()
        #expect(model.rows[0].status == .fail)
        #expect(model.rows[0].detail == "invalid host")
    }

    @Test func cancellingARunInterruptsTheRunningRow() async {
        let model = DiagnosticsModel.scripted(probeDelay: .seconds(60))
        let run = Task { await model.runAll() }
        #expect(await wait { model.rows[0].status == .running })
        #expect(model.isRunning)
        run.cancel()
        await run.value
        #expect(model.rows[0].status == .interrupted)
        #expect(!model.isRunning)
    }

    @Test func secondRunWhileRunningIsIgnored() async {
        let model = DiagnosticsModel.scripted(probeDelay: .seconds(60))
        let first = Task { await model.runAll() }
        #expect(await wait { model.rows[0].status == .running })
        // Ignored: it returns while the first run's 60 s probe is still running (no wall-clock bound, IN-02).
        await model.runAll()
        #expect(model.isRunning)
        #expect(model.rows[0].status == .running)
        first.cancel()
        await first.value
        #expect(!model.isRunning)
    }

    private func wait(_ timeout: Duration = .seconds(60), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    // MARK: Terminal rows (S2, S3, S3b, S3c, S4)

    private func row(_ model: DiagnosticsModel, _ id: RowID) -> DiagnosticsRow {
        model.rows.first { $0.id == id }!
    }

    @Test func originControlPassesOnlyOnAnUnmarked403() throws {
        #expect(try DiagnosticsModel.originControlDetail(status: 403, marker: false) == "refused status=403")
        #expect(throws: RowFailure.self) { try DiagnosticsModel.originControlDetail(status: nil, marker: false) }
        #expect(throws: RowFailure.self) { try DiagnosticsModel.originControlDetail(status: 403, marker: true) }
        #expect(throws: RowFailure.self) { try DiagnosticsModel.originControlDetail(status: 401, marker: false) }
    }

    @Test func scriptedRunAllPassesTerminalRows() async {
        let model = DiagnosticsModel.scripted()
        await model.runAll()
        let s2 = row(model, .S2)
        #expect(s2.status == .pass)
        #expect(s2.detail.contains("capLength=25"))
        #expect(s2.detail.contains("session=demo"))
        let s3 = row(model, .S3)
        #expect(s3.status == .pass)
        #expect(s3.detail.contains("replay=full"))
        #expect(s3.detail.contains("offset=7"))
        #expect(row(model, .S3b).status == .skip)
        let s3c = row(model, .S3c)
        #expect(s3c.status == .skip)
        #expect(s3c.detail == "not needed: S3 passed")
        #expect(row(model, .S4).status == .skip)
    }

    @Test func resultsNeverContainTheScriptedCapabilities() async {
        let model = DiagnosticsModel.scripted()
        await model.runAll()
        let json = model.resultsJSON()
        #expect(!json.contains("SCRIPTED-SESSION-CAP-7f3a"))
        #expect(!json.contains("SCRIPTED-DESKTOP-CAP-91c2"))
    }

    @Test func undecodableMetaFailsS3AsBadMeta() async {
        let model = DiagnosticsModel.scripted(terminal: [Data([0x20, 0x7B])])
        await model.run(.S3)
        let s3 = row(model, .S3)
        #expect(s3.status == .fail)
        #expect(s3.detail.contains("badMeta"))
    }

    @Test func missingPongFailsS3AfterTheDeadline() async {
        let grid = Data([0x02, 0x00, 0x50, 0x00, 0x18])
        let replay = Data([0x20]) + Data(#"{"replay":"full"}"#.utf8)
        let offset = Data([0x20]) + Data(#"{"offset":7}"#.utf8)
        let model = DiagnosticsModel.scripted(terminal: [grid, replay, offset])
        model.pongDeadline = .milliseconds(200)
        await model.run(.S3)
        let s3 = row(model, .S3)
        #expect(s3.status == .fail)
        #expect(s3.detail.contains("pong timeout"))
    }

    @Test func absentTargetSessionFailsS2WithoutMinting() async {
        let model = DiagnosticsModel.scripted()
        model.sessionName = "not-listed"
        await model.run(.S2)
        let s2 = row(model, .S2)
        #expect(s2.status == .fail)
        #expect(s2.detail.contains("target-session-not-shared"))
        #expect(!s2.detail.contains("capLength"))
    }

    // MARK: Desktop rows (S5, S6, S7, S3d, S8)

    // S3d, S6 and S7 exist in Debug builds only (03-07, DESK-13); hosted tests build Debug.
    #if DEBUG
    @Test func scriptedRunAllPassesDesktopRows() async {
        let model = DiagnosticsModel.scripted()
        await model.runAll()
        let s6 = row(model, .S6)
        #expect(s6.status == .pass)
        #expect(s6.detail.contains("capLength=25"))
        #expect(s6.detail.contains("video: manual"))
        let s8 = row(model, .S8)
        #expect(s8.status == .pass)
        #expect(s8.detail.contains("version=scripted"))
        #expect(s8.detail.contains("viewer=0123456789abcdef"))
        for id in [RowID.S5, .S7, .S3d] {
            #expect(row(model, id).status == .skip)
            #expect(row(model, id).detail == "manual")
        }
    }
    #endif

    @Test func serverHelloWithWrongVersionFailsS8() async {
        let hello = #"{"type":"hello","v":2,"viewer":"0123456789abcdef","caps":{"video":1}}"#
        let model = DiagnosticsModel.scripted(desktop: [hello])
        await model.run(.S8)
        let s8 = row(model, .S8)
        #expect(s8.status == .fail)
        #expect(s8.detail.contains("version"))
    }

    @Test func silentMacFailsS8WithHelloTimeout() async {
        let model = DiagnosticsModel.scripted(desktop: [])
        model.helloDeadline = .milliseconds(200)
        await model.run(.S8)
        let s8 = row(model, .S8)
        #expect(s8.status == .fail)
        #expect(s8.detail.contains("hello timeout"))
    }

    #if DEBUG
    @Test func humanAnswersLandInTheResultsJSON() async throws {
        let model = DiagnosticsModel.scripted()
        model.setHuman(.S5, "Prompt at S3")
        model.setHuman(.S6, "Yes")
        model.setHuman(.S7, "No")
        model.setHuman(.S3d, "Yes")
        model.setHuman(.S4, "Yes")
        await model.runAll()
        // An answered manual row keeps its answer; runAll does not overwrite it with "manual".
        #expect(row(model, .S7).human == "No")
        #expect(row(model, .S7).status == .fail)
        #expect(row(model, .S5).status == .pass)
        let object = try JSONSerialization.jsonObject(with: Data(model.resultsJSON().utf8)) as! [String: Any]
        let rows = object["rows"] as! [[String: Any]]
        func human(_ id: String) -> String? { rows.first { $0["id"] as? String == id }?["human"] as? String }
        #expect(human("S5") == "Prompt at S3")
        #expect(human("S6") == "Yes")
        #expect(human("S7") == "No")
        #expect(human("S3d") == "Yes")
        #expect(human("S4") == "Yes")
    }
    #endif

    // MARK: Row E (error shapes, plan 02-06)

    @Test func recordingTwoScenariosAppendsTwoRecords() async {
        let model = DiagnosticsModel.scripted()
        model.errorScenario = .nothingShared
        await model.recordErrorShape()
        model.errorScenario = .tailscaleOff
        await model.recordErrorShape()
        #expect(model.errorShapes.map(\.scenario) == [.nothingShared, .tailscaleOff])
        for record in model.errorShapes {
            #expect(record.shape?.urlErrorCode == -1004)
            #expect(record.status == nil)
            #expect(record.kind == "refused")
        }
        #expect(row(model, .E).detail == "2 recorded")
    }

    @Test func resultsJSONCarriesErrorShapesWithoutTheTargetHost() async throws {
        let model = DiagnosticsModel.scripted()
        model.errorTarget = "secret-target.example.invalid"
        await model.recordErrorShape()
        let json = model.resultsJSON()
        #expect(!json.contains("secret-target"))
        #expect(!json.contains("cap="))
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        let shapes = object["errorShapes"] as! [[String: Any]]
        #expect(shapes.count == 1)
        #expect(shapes[0]["scenario"] as? String == "nothingShared")
        #expect(shapes[0]["kind"] as? String == "refused")
        #expect(shapes[0]["tailscaleInterfaceUp"] is Bool)
        #expect(object["schema"] as? Int == 1)
    }

    @Test func runAllNeverRunsRowE() async {
        let model = DiagnosticsModel.scripted()
        await model.runAll()
        #expect(model.errorShapes.isEmpty)
        #expect(row(model, .E).status == .skip)
        #expect(row(model, .E).detail == "manual")
        await model.run(.E)
        #expect(model.errorShapes.isEmpty)
    }

    @Test func runAllLeavesNoRowInItsInitialState() async {
        let model = DiagnosticsModel.scripted()
        await model.runAll()
        #expect(model.rows.allSatisfy { $0.status != .pending && $0.status != .running })
        #expect(model.rows.map(\.id) == RowID.allCases)
    }
}
