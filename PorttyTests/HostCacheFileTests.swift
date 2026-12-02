import Foundation
import PorttyKit
import Testing
@testable import Portty

@Suite("HostCacheFileTests")
struct HostCacheFileTests {
    let directory = FileManager.default.temporaryDirectory.appending(path: "HostCacheFileTests-\(UUID().uuidString)")
    var url: URL { directory.appending(path: "hosts.json") }

    static let cache = HostCache(
        refreshedAt: Date(timeIntervalSince1970: 1_796_000_000),
        hosts: [HostRecord(
            fqdn: "mac-1.tailnet.invalid", source: .tailscale, lastState: .ready, seenPortty: true, desktopAlways: true,
            sessions: [CachedSession(id: "abc123", name: "main")])])

    private func cleanUp() { try? FileManager.default.removeItem(at: directory) }

    @Test func missingFileLoadsNil() {
        defer { cleanUp() }
        #expect(HostCacheFile(url: url).load() == nil)
    }

    @Test func saveThenLoadRoundTrips() throws {
        defer { cleanUp() }
        let file = HostCacheFile(url: url)
        try file.save(Self.cache)
        #expect(file.load() == Self.cache)
    }

    /// WR-04: typed Macs live only in this file, so a file that does not decode is kept as hosts.json.corrupt.
    @Test func corruptFileLoadsNilAndIsMovedAsideNotDeleted() throws {
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        #expect(HostCacheFile(url: url).load() == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        let aside = url.appendingPathExtension("corrupt")
        #expect(try Data(contentsOf: aside) == Data("not json".utf8))
    }

    @Test func savedFileIsExcludedFromBackup() throws {
        defer { cleanUp() }
        try HostCacheFile(url: url).save(Self.cache)
        let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    @Test func defaultURLIsInApplicationSupport() {
        #expect(HostCacheFile.defaultURL == URL.applicationSupportDirectory.appending(path: "hosts.json"))
    }
}
