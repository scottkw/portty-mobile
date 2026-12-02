import Foundation
import Testing
@testable import PorttyKit

@Suite("HostCacheTests")
struct HostCacheTests {
    private let sample = HostCache(
        refreshedAt: Date(timeIntervalSince1970: 1_796_119_200),
        hosts: [
            HostRecord(fqdn: "studio.tailnet.invalid", source: .tailscale, lastState: .ready, seenPortty: true,
                       desktopAlways: true, sessions: [CachedSession(id: "s1", name: "work")]),
            HostRecord(fqdn: "typed.tailnet.invalid", source: .typed, lastState: .nothingShared, seenPortty: false,
                       desktopAlways: false, sessions: []),
        ]
    )

    @Test func roundTrips() throws {
        #expect(try HostCache.decode(sample.encoded()) == sample)
    }

    @Test func emptyCacheAndNilStateRoundTrip() throws {
        let cache = HostCache(refreshedAt: nil, hosts: [
            HostRecord(fqdn: "a.tailnet.invalid", source: .typed, lastState: nil, seenPortty: false, desktopAlways: false, sessions: []),
        ])
        #expect(try HostCache.decode(cache.encoded()) == cache)
        #expect(try HostCache.decode(HostCache(refreshedAt: nil, hosts: []).encoded()).hosts.isEmpty)
    }

    /// WR-04: a state written by a newer build must not throw away the cache and its typed Macs.
    @Test func anUnknownLastStateDecodesAsNilAndKeepsTheTypedMac() throws {
        let json = #"{"version":1,"hosts":[{"fqdn":"typed.tailnet.invalid","source":"typed","lastState":"desktopBusy","seenPortty":true,"desktopAlways":false,"sessions":[]}]}"#
        let cache = try HostCache.decode(Data(json.utf8))
        #expect(cache.hosts == [HostRecord(fqdn: "typed.tailnet.invalid", source: .typed, lastState: nil, seenPortty: true, desktopAlways: false, sessions: [])])
    }

    /// The cache may hold names, source, state flags and session id and name. A new key (a capability, token or
    /// secret) must fail this test.
    @Test func encodedKeySetIsExactlyTheDecidedContents() throws {
        let root = try #require(try JSONSerialization.jsonObject(with: sample.encoded()) as? [String: Any])
        #expect(Set(root.keys) == ["version", "refreshedAt", "hosts"])
        var recordKeys = Set<String>()
        var sessionKeys = Set<String>()
        for host in try #require(root["hosts"] as? [[String: Any]]) {
            recordKeys.formUnion(host.keys)
            for session in try #require(host["sessions"] as? [[String: Any]]) { sessionKeys.formUnion(session.keys) }
        }
        #expect(recordKeys == ["fqdn", "source", "lastState", "seenPortty", "desktopAlways", "sessions"])
        #expect(sessionKeys == ["id", "name"])
    }

    @Test func otherVersionsThrow() throws {
        let json = #"{"version":2,"hosts":[]}"#
        #expect(throws: HostCacheError.unsupportedVersion(2)) { try HostCache.decode(Data(json.utf8)) }
    }

    @Test(arguments: ["not json", #"{"version":1}"#, #"{"hosts":[]}"#, #"{"version":1,"hosts":[{"fqdn":"a.b.invalid"}]}"#])
    func malformedThrows(body: String) {
        #expect(throws: HostCacheError.malformed) { try HostCache.decode(Data(body.utf8)) }
    }

    @Test func displayNameIsTheFirstLabel() {
        let record = HostRecord(fqdn: "studio.tailnet.invalid", source: .typed, lastState: nil, seenPortty: false, desktopAlways: false, sessions: [])
        #expect(record.displayName == "studio")
    }

    @Test func sortsByDisplayNameCaseInsensitivelyThenFqdn() {
        func record(_ fqdn: String) -> HostRecord {
            HostRecord(fqdn: fqdn, source: .typed, lastState: nil, seenPortty: false, desktopAlways: false, sessions: [])
        }
        let sorted = HostRecord.sortedForDisplay([
            record("zed.a.invalid"), record("Alpha.b.invalid"), record("alpha.a.invalid"), record("mid.a.invalid"),
        ])
        #expect(sorted.map(\.fqdn) == ["alpha.a.invalid", "Alpha.b.invalid", "mid.a.invalid", "zed.a.invalid"])
    }

    @Test func sortKeepsInputOrderForEqualKeys() {
        let a = HostRecord(fqdn: "x.a.invalid", source: .typed, lastState: nil, seenPortty: false, desktopAlways: false, sessions: [])
        let b = HostRecord(fqdn: "x.a.invalid", source: .tailscale, lastState: nil, seenPortty: false, desktopAlways: false, sessions: [])
        #expect(HostRecord.sortedForDisplay([a, b]).map(\.source) == [.typed, .tailscale])
        #expect(HostRecord.sortedForDisplay([b, a]).map(\.source) == [.tailscale, .typed])
    }
}
