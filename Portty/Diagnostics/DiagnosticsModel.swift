#if DIAGNOSTICS
import Foundation
import Observation
import PorttyKit
import UIKit

enum RowID: String, Codable, Sendable, CaseIterable {
    case S1, S2, S3, S3b, S3c, S3d, S4, S5, S6, S7, S8
}

enum RowStatus: String, Codable, Sendable {
    case pending, running, pass, fail, skip, interrupted
}

struct DiagnosticsRow: Identifiable {
    let id: RowID
    let title: String
    var status: RowStatus = .pending
    var ms: Int?
    var detail = ""
    var human: String?
}

@MainActor @Observable
final class DiagnosticsModel {
    static let hostKey = "diagnostics.host"

    /// Never compiled in: empty until the user types one or passes it with -diagnostics-autorun.
    var host: String
    var rows: [DiagnosticsRow] = [DiagnosticsRow(id: .S1, title: "GET /api/sessions/meta")]
    var isRunning = false

    /// The host value that selects the built-in fake Mac instead of the network.
    static let scriptedHost = "scripted"
    private var script = MacScript.demo

    init(host: String = UserDefaults.standard.string(forKey: DiagnosticsModel.hostKey) ?? "") {
        self.host = host
    }

    static func scripted() -> DiagnosticsModel {
        DiagnosticsModel(host: scriptedHost)
    }

    static func scripted(probeDelay: Duration) -> DiagnosticsModel {
        let model = scripted()
        model.script.probeDelay = probeDelay
        return model
    }

    func saveHost() {
        UserDefaults.standard.set(host, forKey: Self.hostKey)
    }

    /// Rows never run concurrently: a call while a run is in progress is ignored.
    func run(_ id: DiagnosticsRow.ID) async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        await perform(id)
    }

    func runAll() async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        for row in rows {
            if Task.isCancelled { break }
            await perform(row.id)
        }
    }

    private func perform(_ id: DiagnosticsRow.ID) async {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].status = .running
        let start = ContinuousClock.now
        let (result, detail) = await execute(id)
        let elapsed = start.duration(to: .now)
        // Cancelling a run interrupts the row it was on, whatever error the transport surfaced.
        rows[index].status = Task.isCancelled && result != .pass ? .interrupted : result
        rows[index].detail = detail
        rows[index].ms = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
    }

    private func execute(_ id: DiagnosticsRow.ID) async -> (RowStatus, String) {
        switch id {
        case .S1: await runS1()
        default: (.skip, "not implemented in this plan")
        }
    }

    private func runS1() async -> (RowStatus, String) {
        let backend: any MacBackend
        if host.lowercased() == Self.scriptedHost {
            backend = ScriptedMacBackend(script: script)
        } else {
            do {
                backend = LiveMacBackend(host: try MacHost(host))
            } catch {
                return (.fail, "invalid host")
            }
        }
        do {
            let probe = try await backend.probe()
            return (.pass, "sessions=\(probe.sessions.count) desktopAlways=\(probe.desktopAlways)")
        } catch let error as MacBackendError {
            return (.fail, Self.describe(error))
        } catch is CancellationError {
            return (.interrupted, "cancelled")
        } catch {
            return (.fail, "error: \(type(of: error))")
        }
    }

    private static func describe(_ error: MacBackendError) -> String {
        switch error {
        case .unreachable(let code): "unreachable: \(code)"
        case .otherAccount: "http 403 other-account"
        case .notPortty(let status): "http \(status) not-portty"
        case .macFault: "http 503 mac-fault"
        case .unexpectedStatus(let status): "http \(status)"
        case .malformedResponse(let why): "malformed: \(why)"
        default: "\(error)"
        }
    }

    // MARK: Results

    private struct Results: Encodable {
        struct Row: Encodable {
            let id: String
            let status: String
            let ms: Int?
            let detail: String
            let human: String?
        }

        let schema = 1
        let host: String
        let device: String
        let system: String
        let build: String
        let appVersion: String
        let rows: [Row]
    }

    func resultsJSON() -> String {
        var uts = utsname()
        uname(&uts)
        let machine = withUnsafeBytes(of: &uts.machine) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        let info = Bundle.main.infoDictionary!
        let results = Results(
            host: host,
            device: machine,
            system: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            build: info["CFBundleVersion"] as! String,
            appVersion: info["CFBundleShortVersionString"] as! String,
            rows: rows.map { Results.Row(id: $0.id.rawValue, status: $0.status.rawValue, ms: $0.ms, detail: $0.detail, human: $0.human) }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try! encoder.encode(results), as: UTF8.self)
    }

    // MARK: Headless mode

    /// `-diagnostics-autorun <host>`: run every automatable row, print one PORTTY-DIAG line, exit 0/1; 2 on watchdog.
    static func autorun(arguments: [String]) {
        let flag = arguments.firstIndex(of: "-diagnostics-autorun")!
        let host = arguments.indices.contains(flag + 1) ? arguments[flag + 1] : ""
        let model = DiagnosticsModel(host: host)

        Task {
            await model.runAll()
            write("PORTTY-DIAG \(model.resultsJSON())\n")
            let failed = model.rows.contains { $0.status == .fail || $0.status == .interrupted }
            exit(failed ? 1 : 0)
        }
        Task.detached {
            do { try await Task.sleep(for: .seconds(180)) } catch { return }
            write("PORTTY-DIAG-TIMEOUT\n")
            exit(2)
        }
    }

    private nonisolated static func write(_ line: String) {
        FileHandle.standardOutput.write(Data(line.utf8))
    }
}
#endif
