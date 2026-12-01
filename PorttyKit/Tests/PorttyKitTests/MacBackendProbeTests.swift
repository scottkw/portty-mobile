import Foundation
import Testing
@testable import PorttyKit

@Suite("MacBackendProbeTests")
struct MacBackendProbeTests {
    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/probe"))
        return try Data(contentsOf: url)
    }

    // MARK: MacHost

    @Test func hostNormalizesAndBuildsByteExactOrigin() throws {
        let host = try MacHost("Build-Mac.Example.")
        #expect(host.fqdn == "build-mac.example")
        #expect(host.origin == "https://build-mac.example:7444")
        #expect(host.httpsURL(path: "/api/sessions/meta").absoluteString == "https://build-mac.example:7444/api/sessions/meta")
    }

    @Test func webSocketURLUsesWssAndQuery() throws {
        let host = try MacHost("a.b")
        let url = host.webSocketURL(path: "/sessions/s1/ws", query: [URLQueryItem(name: "cap", value: "x")])
        #expect(url.scheme == "wss")
        #expect(url.host == "a.b")
        #expect(url.port == 7444)
        #expect(url.path == "/sessions/s1/ws")
    }

    @Test func httpsURLCarriesAQueryForThePageGate() throws {
        let host = try MacHost("a.b")
        let url = host.httpsURL(path: "/desktop/", query: [URLQueryItem(name: "cap", value: "x.y")])
        #expect(url.absoluteString == "https://a.b:7444/desktop/?cap=x.y")
    }

    @Test(arguments: ["", "   "])
    func emptyHostIsRejected(raw: String) {
        #expect(throws: MacHostError.empty) { try MacHost(raw) }
    }

    @Test(arguments: ["https://a.b", "a.b:7444", "a.b/x", "a b.c", "nodot", "a_b.c"])
    func malformedHostIsRejected(raw: String) {
        #expect(throws: MacHostError.invalid(raw)) { try MacHost(raw) }
    }

    // MARK: MacProbe.decode

    @Test func probeDecodesSessionsAndDesktopFlag() throws {
        let body = try fixture("sessions-meta")
        let probe = try MacProbe.decode(status: 200, headers: ["x-portty-desktop": "always"], body: body)
        #expect(probe.sessions.map(\.id) == ["s1", "s2"])
        #expect(probe.sessions.map(\.name) == ["build", "notes"])
        #expect(probe.desktopAlways)
    }

    @Test func probeHeaderNameIsCaseInsensitiveAndValueExact() throws {
        let body = try fixture("sessions-meta")
        #expect(try MacProbe.decode(status: 200, headers: ["X-Portty-Desktop": "always"], body: body).desktopAlways)
        #expect(try MacProbe.decode(status: 200, headers: [:], body: body).desktopAlways == false)
        #expect(try MacProbe.decode(status: 200, headers: ["x-portty-desktop": "off"], body: body).desktopAlways == false)
    }

    @Test func emptyArrayIsValidNotAnError() throws {
        let probe = try MacProbe.decode(status: 200, headers: [:], body: Data("[]".utf8))
        #expect(probe.sessions == [])
    }

    @Test func nonArrayBodyIsMalformed() {
        do {
            _ = try MacProbe.decode(status: 200, headers: [:], body: Data(#"{"x":1}"#.utf8))
            Issue.record("expected throw")
        } catch let error as MacBackendError {
            guard case .malformedResponse = error else {
                Issue.record("expected malformedResponse, got \(error)")
                return
            }
        } catch {
            Issue.record("unexpected error type \(error)")
        }
    }

    @Test func probeNon200IsClassified() {
        #expect(throws: MacBackendError.otherAccount) {
            try MacProbe.decode(status: 403, headers: ["X-Portty": "1"], body: Data())
        }
    }

    // MARK: classify

    @Test(arguments: [
        (403, ["X-Portty": "1"], MacBackendError.Context.probe, MacBackendError.otherAccount),
        (403, [:], .probe, .notPortty(status: 403)),
        (404, [:], .probe, .notPortty(status: 404)),
        (404, [:], .sessionCap, .notShared),
        (404, [:], .desktopCap, .desktopOff),
        (415, [:], .sessionCap, .unsupportedMediaType),
        (503, [:], .probe, .macFault),
        (418, [:], .probe, .unexpectedStatus(418)),
    ])
    func classifyTable(status: Int, headers: [String: String], context: MacBackendError.Context, expected: MacBackendError) {
        #expect(MacBackendError.classify(status: status, headers: headers, context: context) == expected)
    }

    // MARK: Default implementations

    /// A conformer written before sessionInfo and pluginConfig existed (02-01's RecordingBackend is one).
    private struct LegacyBackend: MacBackend {
        func probe() async throws -> MacProbe { MacProbe(sessions: [], desktopAlways: false) }
        func mintSessionCap(sessionID: String) async throws -> Capability { Capability(token: "x") }
        func mintDesktopCap() async throws -> Capability { Capability(token: "x") }
        func openTerminal(sessionID: String, cap: Capability, resume: UInt64?) async throws -> any WireConnection {
            throw MacBackendError.notShared
        }
        func openDesktopSignal(cap: Capability) async throws -> any WireConnection { throw MacBackendError.desktopOff }
    }

    @Test func missingImplementationsThrowInsteadOfReturningAValue() async {
        let backend = LegacyBackend()
        await #expect(throws: MacBackendError.unsupported("sessionInfo")) {
            try await backend.sessionInfo(sessionID: "s1", cap: Capability(token: "x"))
        }
        await #expect(throws: MacBackendError.unsupported("pluginConfig")) {
            try await backend.pluginConfig(cap: Capability(token: "x"))
        }
    }

    @Test func unreachableCarriesAKindNotAString() {
        #expect(MacBackendError.unreachable(.refused) != MacBackendError.unreachable(.timeout))
        #expect(MacBackendError.unreachable(.other(-1011)) == MacBackendError.unreachable(.other(-1011)))
    }

    // MARK: Capability

    @Test func capabilityDecodesAndRedacts() throws {
        let cap = try Capability.decode(status: 200, headers: [:], body: Data(#"{"cap":"abc"}"#.utf8), context: .sessionCap)
        #expect(cap.token == "abc")
        #expect(cap.length == 3)
        #expect(String(describing: cap) == "Capability(length: 3)")
        #expect(String(reflecting: cap) == "Capability(length: 3)")
        #expect(!"\(cap)".contains("abc"))
    }

    @Test(arguments: [#"{"cap":""}"#, "{}"])
    func capabilityMissingOrEmptyIsMalformed(json: String) {
        do {
            _ = try Capability.decode(status: 200, headers: [:], body: Data(json.utf8), context: .sessionCap)
            Issue.record("expected throw")
        } catch let error as MacBackendError {
            guard case .malformedResponse = error else {
                Issue.record("expected malformedResponse, got \(error)")
                return
            }
        } catch {
            Issue.record("unexpected error type \(error)")
        }
    }
}
