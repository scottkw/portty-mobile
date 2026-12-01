import Foundation
import Testing
@testable import PorttyKit

// Fixtures session-info.json and plugin-config.json are hand-written from the Mac source
// (~/dev/portty internal/webserver/server.go sessionListItem, internal/daemon/api.go
// guestPluginConfigJSON), keys verbatim. No real host, name or token. The live run in plan 02-06
// exercises the real responses.
@Suite("SessionInfoAndFontTests")
struct SessionInfoAndFontTests {
    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/probe"))
        return try Data(contentsOf: url)
    }

    private func info(_ json: String, status: Int = 200) throws -> SessionInfo {
        try SessionInfo.decode(status: status, headers: [:], body: Data(json.utf8))
    }

    // MARK: SessionInfo

    @Test func fixtureDecodesAsWritable() throws {
        let decoded = try SessionInfo.decode(status: 200, headers: [:], body: try fixture("session-info"))
        #expect(decoded.id == "0123abcd")
        #expect(decoded.name == "build")
        #expect(decoded.status == "running")
        #expect(decoded.hostname == "mac")
        #expect(decoded.perms == "read,write")
        #expect(!decoded.isReadOnly)
    }

    @Test(arguments: [
        (#","perms":"read,write""#, false),
        (#","perms":"read""#, true),
        (#","perms":"read,files.read""#, true),
        (#","perms":" read , write ""#, false),
        (#","perms":"""#, true),
        ("", true),
    ])
    func permsDecideReadOnly(permsField: String, readOnly: Bool) throws {
        let decoded = try info(#"{"id":"a","name":"b","status":"running","hostname":"h"\#(permsField)}"#)
        #expect(decoded.isReadOnly == readOnly)
    }

    @Test(arguments: [
        #"{"name":"b","status":"running","hostname":"h"}"#,
        #"{"id":"a","status":"running","hostname":"h"}"#,
        "[]",
        "",
    ])
    func missingRequiredKeysAreMalformedWithoutEchoingTheBody(json: String) {
        do {
            _ = try info(json)
            Issue.record("expected throw")
        } catch let error as MacBackendError {
            guard case .malformedResponse(let text) = error else {
                Issue.record("expected malformedResponse, got \(error)")
                return
            }
            #expect(!text.contains("hostname"))
        } catch {
            Issue.record("unexpected error type \(error)")
        }
    }

    @Test func infoNon200IsClassifiedAsSessionCap() {
        #expect(throws: MacBackendError.notShared) { try info("", status: 404) }
        #expect(throws: MacBackendError.otherAccount) {
            try SessionInfo.decode(status: 403, headers: ["x-portty": "1"], body: Data())
        }
    }

    // MARK: TerminalFont

    private func font(_ json: String) -> TerminalFont? {
        TerminalFont.parse(pluginConfig: Data(json.utf8))
    }

    @Test func fixtureYieldsTheMacFont() throws {
        #expect(TerminalFont.parse(pluginConfig: try fixture("plugin-config")) == TerminalFont(family: "MesloLGS NF", size: 13))
    }

    @Test func familyIsTrimmedAndEmptyKeepsTheDefaultStack() {
        #expect(font(#"{"terminalFont":{"family":"  X  ","size":12}}"#) == TerminalFont(family: "X", size: 12))
        #expect(font(#"{"terminalFont":{"family":"","size":12}}"#) == TerminalFont(family: "", size: 12))
        #expect(font(#"{"terminalFont":{"family":"   ","size":12}}"#) == TerminalFont(family: "", size: 12))
    }

    @Test(arguments: [6, 13, 32])
    func sizeInRangeIsKept(size: Int) {
        #expect(font(#"{"terminalFont":{"family":"X","size":\#(size)}}"#)?.size == size)
    }

    @Test(arguments: ["5", "33", "13.5", #""13""#, "null", "true", "0", "-1"])
    func sizeOutOfRangeOrWrongTypeIsNil(size: String) {
        #expect(font(#"{"terminalFont":{"family":"X","size":\#(size)}}"#) == nil)
    }

    @Test(arguments: [
        #"a\"b"#, "a'b", "a;b", "a{b", "a}b", #"a\\b"#, #"a\u0007b"#, #"a\u007fb"#, #"a\u009fb"#, #"a\nb"#,
    ])
    func unsafeFamilyIsNil(family: String) {
        #expect(font(#"{"terminalFont":{"family":"\#(family)","size":13}}"#) == nil)
    }

    @Test func familyLengthIsCountedInUnicodeScalars() {
        let ok = String(repeating: "a", count: 64)
        let tooLong = String(repeating: "a", count: 65)
        #expect(font(#"{"terminalFont":{"family":"\#(ok)","size":13}}"#)?.family == ok)
        #expect(font(#"{"terminalFont":{"family":"\#(tooLong)","size":13}}"#) == nil)
        // 64 scalars that are 2 UTF-16 units each still pass; one more fails.
        let wide = String(repeating: "\u{1F600}", count: 64)
        #expect(font(#"{"terminalFont":{"family":"\#(wide)","size":13}}"#)?.family == wide)
        #expect(font(#"{"terminalFont":{"family":"\#(wide)a","size":13}}"#) == nil)
    }

    @Test(arguments: [
        "{}",
        #"{"terminalFont":null}"#,
        #"{"terminalFont":"MesloLGS NF"}"#,
        #"{"terminalFont":[]}"#,
        #"{"terminalFont":{"size":13}}"#,
        #"{"terminalFont":{"family":13,"size":13}}"#,
        #"{"terminalFont":{"family":"X"}}"#,
        "[]",
        "",
    ])
    func missingOrMalformedFontIsNil(json: String) {
        #expect(font(json) == nil)
    }

    // MARK: decodePluginConfig

    @Test func pluginConfigDecodesTheFontAndTreatsAMissingOneAsNil() throws {
        let body = try fixture("plugin-config")
        #expect(try TerminalFont.decodePluginConfig(status: 200, headers: [:], body: body) == TerminalFont(family: "MesloLGS NF", size: 13))
        #expect(try TerminalFont.decodePluginConfig(status: 200, headers: [:], body: Data("{}".utf8)) == nil)
        #expect(try TerminalFont.decodePluginConfig(status: 200, headers: [:], body: Data(#"{"terminalFont":{"family":"a;b","size":13}}"#.utf8)) == nil)
    }

    @Test(arguments: ["[]", "", "null", "7"])
    func pluginConfigThatIsNotAnObjectIsMalformed(json: String) {
        do {
            _ = try TerminalFont.decodePluginConfig(status: 200, headers: [:], body: Data(json.utf8))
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

    @Test func pluginConfigNon200IsClassified() {
        #expect(throws: MacBackendError.notShared) {
            try TerminalFont.decodePluginConfig(status: 404, headers: [:], body: Data())
        }
        #expect(throws: MacBackendError.macFault) {
            try TerminalFont.decodePluginConfig(status: 503, headers: [:], body: Data())
        }
    }
}
