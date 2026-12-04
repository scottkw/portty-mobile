import Foundation
import Testing
@testable import PorttyKit

@Suite("SurfaceRefTests")
struct SurfaceRefTests {
    private let host = try! MacHost("studio.tailnet.invalid")
    private var session: SurfaceRef { SurfaceRef(host: host, kind: .session(id: "s1")) }
    private var desktop: SurfaceRef { SurfaceRef(host: host, kind: .desktop) }

    private func keys(_ data: Data) throws -> Set<String> {
        try Set(#require(try JSONSerialization.jsonObject(with: data) as? [String: Any]).keys)
    }

    @Test func roundTrips() {
        #expect(SurfaceRef.decode(session.encoded()) == session)
        #expect(SurfaceRef.decode(desktop.encoded()) == desktop)
    }

    /// T-04-01: a new key (a capability, token, URL or terminal content) must fail this test.
    @Test func encodedKeysAreExactlyTheContract() throws {
        #expect(try keys(session.encoded()) == ["v", "host", "kind", "sessionID"])
        #expect(try keys(desktop.encoded()) == ["v", "host", "kind"])
        let window = try JSONEncoder().encode(WindowValue(surface: session))
        #expect(try keys(window) == ["v", "id", "surface"])
    }

    @Test(arguments: [
        #"{"v":2,"host":"studio.tailnet.invalid","kind":"desktop"}"#,
        #"{"host":"studio.tailnet.invalid","kind":"desktop"}"#,
        #"{"v":1,"host":"not a host","kind":"desktop"}"#,
        #"{"v":1,"host":"localhost","kind":"desktop"}"#,
        #"{"v":1,"host":"studio.tailnet.invalid","kind":"session","sessionID":""}"#,
        #"{"v":1,"host":"studio.tailnet.invalid","kind":"session"}"#,
        #"{"v":1,"host":"studio.tailnet.invalid","kind":"session","sessionID":"\#(String(repeating: "a", count: 129))"}"#,
        #"{"v":1,"host":"studio.tailnet.invalid","kind":"window"}"#,
    ])
    func rejectsBadValues(_ json: String) {
        #expect(SurfaceRef.decode(Data(json.utf8)) == nil)
    }

    @Test func acceptsTheLongestSessionID() {
        let id = String(repeating: "a", count: 128)
        let json = #"{"v":1,"host":"studio.tailnet.invalid","kind":"session","sessionID":"\#(id)"}"#
        #expect(SurfaceRef.decode(Data(json.utf8))?.kind == .session(id: id))
    }

    @Test func windowValueRoundTrips() throws {
        let window = WindowValue(surface: session)
        #expect(try JSONDecoder().decode(WindowValue.self, from: JSONEncoder().encode(window)) == window)
        let empty = WindowValue()
        #expect(try JSONDecoder().decode(WindowValue.self, from: JSONEncoder().encode(empty)) == empty)
    }

    /// Fail soft: an unreadable surface opens an empty window and keeps the window's id.
    @Test func windowValueWithAnUnknownSurfaceVersionKeepsItsID() throws {
        let id = UUID()
        let json = #"{"v":1,"id":"\#(id.uuidString)","surface":{"v":9,"host":"studio.tailnet.invalid","kind":"desktop"}}"#
        let window = try JSONDecoder().decode(WindowValue.self, from: Data(json.utf8))
        #expect(window.id == id)
        #expect(window.surface == nil)
    }

    @Test func windowValueOfAnUnknownVersionOrGarbageOpensEmpty() throws {
        let newer = #"{"v":2,"id":"\#(UUID().uuidString)","surface":{"v":1,"host":"studio.tailnet.invalid","kind":"desktop"}}"#
        #expect(try JSONDecoder().decode(WindowValue.self, from: Data(newer.utf8)).surface == nil)
        #expect(try JSONDecoder().decode(WindowValue.self, from: Data("[1,2]".utf8)).surface == nil)
    }

    /// Two viewers of one session are two windows (CONTEXT D-02).
    @Test func sameSurfaceDifferentIDsAreDifferentWindows() {
        #expect(WindowValue(surface: session) != WindowValue(surface: session))
    }
}
