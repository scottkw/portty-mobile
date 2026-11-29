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
        let model = DiagnosticsModel.scripted(probeDelay: .seconds(5))
        let run = Task { await model.runAll() }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.isRunning)
        #expect(model.rows[0].status == .running)
        run.cancel()
        await run.value
        #expect(model.rows[0].status == .interrupted)
        #expect(!model.isRunning)
    }

    @Test func secondRunWhileRunningIsIgnored() async {
        let model = DiagnosticsModel.scripted(probeDelay: .seconds(5))
        let first = Task { await model.runAll() }
        try? await Task.sleep(for: .milliseconds(50))
        let start = ContinuousClock.now
        await model.runAll()
        #expect(start.duration(to: .now) < .seconds(1))
        #expect(model.isRunning)
        first.cancel()
        await first.value
        #expect(!model.isRunning)
    }
}
