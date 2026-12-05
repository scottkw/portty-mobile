import Foundation
import OSLog
import PorttyKit
import Testing
@testable import Portty

/// SEC-02 at runtime: a scripted terminal session and a scripted desktop session run with planted capability tokens
/// and a planted password-shaped string, then the app's own unified-log entries are read back and searched for them.
@MainActor
@Suite("Sec02LogScanTests")
struct Sec02LogScanTests {
    private func wait(_ timeout: Duration = .seconds(20), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    @Test func plantedSecretsNeverReachTheUnifiedLog() async throws {
        let start = Date()
        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let sessionCap = "SEC02SESSIONCAP\(suffix)"
        let desktopCap = "SEC02DESKTOPCAP\(suffix)"
        let password = "Sec02Pw!\(suffix)"
        let planted = [sessionCap, desktopCap, password]

        let host = try MacHost("mac.example.invalid")
        let output = ScriptStep.server(.binary(Data([0x01]) + Data("demo$ echo \(password)\r\n".utf8)))
        let script = MacScript(
            probe: MacProbe(
                sessions: [SessionMeta(id: "s1", name: "build", status: "running", url: "https://mac.example.invalid:7444/sessions/s1")],
                desktopAlways: true),
            sessionCaps: ["s1": sessionCap],
            desktopCap: desktopCap,
            terminal: [
                .server(.binary(Data([0x02, 0x00, 0x50, 0x00, 0x18]))),
                .server(.binary(Data([0x20]) + Data(#"{"replay":"full"}"#.utf8))),
                output,
                .server(.binary(Data([0x20]) + Data(#"{"offset":40}"#.utf8))),
            ],
            desktop: [
                .expectClient("hello", { message in
                    guard case .text(let text) = message else { return false }
                    return text.contains(#""type":"hello""#)
                }),
                .server(.text(#"{"type":"hello","v":1,"viewer":"0123456789abcdef","caps":{"video":1,"input":1},"rights":{"control":true,"clipboard":true,"surface":true},"version":"scripted"}"#)),
            ])
        let backend = ScriptedMacBackend(script: script)

        // Terminal: live with the planted session cap, output holding the password, then stopped.
        let terminal = TerminalSessionModel(
            route: SessionRoute(host: host, sessionID: "s1", sessionName: "build"), backend: backend,
            defaults: UserDefaults(suiteName: "Sec02LogScanTests.\(suffix)")!)
        await terminal.run()
        #expect(await wait { terminal.status == .live })
        await terminal.stop()

        // Desktop: the planted desktop cap opens the signal; a relayed frame, a malformed event and a bad bridge
        // message all carry the password (the two rejections are logged, so the scan below is not vacuous).
        let desktop = DesktopSessionModel(host: host, backend: backend)
        var posted: [String] = []
        desktop.post = { posted.append($0) }
        _ = await desktop.handle(#"{"v":1,"t":"ready"}"#)
        _ = await desktop.handle(#"{"v":1,"t":"signal.open","n":1}"#)
        let hello = #"{\"type\":\"hello\",\"v\":1,\"note\":\"\#(password)\"}"#
        _ = await desktop.handle(#"{"v":1,"t":"signal.send","n":1,"frame":"\#(hello)"}"#)
        #expect(await wait { posted.contains { $0.contains(#""k":"frame""#) } })
        _ = await desktop.handle(#"{"v":1,"t":"event","e":"picture","d":{"on":"\#(password)"}}"#)
        _ = await desktop.handle(#"{"v":1,"t":"nope","pw":"\#(password)","cap":"\#(desktopCap)"}"#)
        await desktop.stop()
        try await Task.sleep(for: .milliseconds(500))

        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let entries = try store.getEntries(
            at: store.position(date: start),
            matching: NSPredicate(format: "subsystem == %@", "app.portty.mobile"))
        var scanned = 0
        var leaks: [String] = []
        for case let entry as OSLogEntryLog in entries where entry.date >= start {
            scanned += 1
            let message = entry.composedMessage
            if message.contains("cap=") || planted.contains(where: message.contains) {
                leaks.append("[\(entry.category)] a planted value or cap= in an entry")
            }
        }
        print("Sec02LogScanTests scanned \(scanned) app.portty.mobile log entries")
        #expect(scanned > 0, "no app.portty.mobile entries were read back: the scan proves nothing")
        #expect(leaks.isEmpty, "\(leaks)")
    }

    /// RESEARCH Security V7: a planted guest token, run through the scripted blip and deny scenarios, never reaches the
    /// app's unified log, and neither does "cap=".
    @Test func guestTokenNeverLogged() async throws {
        let start = Date()
        let token = "SEC02GUESTTOKEN\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let link = try GuestLink.parse("https://my-mac.tailnet.ts.net:7444/desktop/guest/?cap=\(token)").get()
        let hello = #"{\"type\":\"hello\",\"v\":1}"#

        func guest(_ scenarios: [GuestScenario]) throws -> (DesktopSessionModel, () -> [String]) {
            let backend = ScriptedMacBackend(script: MacScript(
                probe: MacProbe(sessions: [], desktopAlways: false), sessionCaps: [:], desktopCap: nil,
                terminal: [], desktop: [], guest: scenarios))
            let model = DesktopSessionModel(host: try MacHost(link.host), backend: backend, mode: .guest(link))
            var posted: [String] = []
            model.post = { posted.append($0) }
            return (model, { posted })
        }
        func closed(_ posted: () -> [String]) -> Bool { posted().contains { $0.contains(#""k":"close""#) } }
        func opened(_ posted: () -> [String]) -> Int { posted().filter { $0.contains(#""k":"opened""#) }.count }

        // Blip: admitted, dropped, redialled (beforeRedial go), re-admitted.
        let (blip, blipPosted) = try guest([.blip, .readmit])
        _ = await blip.handle(#"{"v":1,"t":"ready"}"#)
        _ = await blip.handle(#"{"v":1,"t":"signal.open","n":1}"#)
        // The page forwards the admission it reads; here it is posted up front, before the drop.
        _ = await blip.handle(#"{"v":1,"t":"event","e":"admission","d":{"state":"admitted"}}"#)
        #expect(await wait { opened(blipPosted) == 1 })
        _ = await blip.handle(#"{"v":1,"t":"signal.send","n":1,"frame":"\#(hello)"}"#)
        #expect(await wait { closed(blipPosted) })
        #expect(await blip.handle(#"{"v":1,"t":"beforeRedial"}"#) == "go")
        _ = await blip.handle(#"{"v":1,"t":"signal.open","n":2}"#)
        #expect(await wait { opened(blipPosted) == 2 })
        _ = await blip.handle(#"{"v":1,"t":"signal.send","n":2,"frame":"\#(hello)"}"#)
        #expect(await wait { blipPosted().filter { $0.contains(#""k":"frame""#) }.count >= 6 })
        // Rejections are logged (without their payload), so the scan below is not vacuous.
        _ = await blip.handle(#"{"v":1,"t":"event","e":"picture","d":{"on":"\#(token)"}}"#)
        _ = await blip.handle(#"{"v":1,"t":"nope","cap":"\#(token)"}"#)
        await blip.stop()

        // Deny: waiting, then 4430.
        let (deny, denyPosted) = try guest([.deny])
        _ = await deny.handle(#"{"v":1,"t":"signal.open","n":1}"#)
        #expect(await wait { opened(denyPosted) == 1 })
        _ = await deny.handle(#"{"v":1,"t":"signal.send","n":1,"frame":"\#(hello)"}"#)
        #expect(await wait { closed(denyPosted) })
        #expect(deny.guestEnded == .denied)
        _ = await deny.handle(#"{"v":1,"t":"check"}"#)
        await deny.stop()
        try await Task.sleep(for: .milliseconds(500))

        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let entries = try store.getEntries(
            at: store.position(date: start),
            matching: NSPredicate(format: "subsystem == %@", "app.portty.mobile"))
        var scanned = 0
        var leaks: [String] = []
        for case let entry as OSLogEntryLog in entries where entry.date >= start {
            scanned += 1
            let message = entry.composedMessage
            if message.contains("cap=") || message.contains(token) {
                leaks.append("[\(entry.category)] the guest token or cap= in an entry")
            }
        }
        print("guestTokenNeverLogged scanned \(scanned) app.portty.mobile log entries")
        #expect(scanned > 0, "no app.portty.mobile entries were read back: the scan proves nothing")
        #expect(leaks.isEmpty, "\(leaks)")
    }
}
