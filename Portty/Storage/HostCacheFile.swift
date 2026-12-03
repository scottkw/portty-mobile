import Foundation
import os
import PorttyKit

/// hosts.json in Application Support: a disposable cache with no credential or capability (DISC-07). Excluded from
/// backup, protected until first unlock. File dates are never read (`refreshedAt` is in the JSON; RESEARCH Pitfall 10).
struct HostCacheFile: Sendable {
    private static let log = Logger(subsystem: "app.portty.mobile", category: "cache")

    let url: URL

    init(url: URL) {
        self.url = url
    }

    static var defaultURL: URL { URL.applicationSupportDirectory.appending(path: "hosts.json") }

    /// No file gives nil. A file that does not decode is moved aside to hosts.json.corrupt, never deleted: typed
    /// Macs live only here (WR-04). The next save starts a fresh hosts.json.
    func load() -> HostCache? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            // Unreadable but maybe fine (for example protected before first unlock): keep it.
            Self.log.error("host cache unreadable: \(String(describing: type(of: error)), privacy: .public)")
            return nil
        }
        do {
            return try HostCache.decode(data)
        } catch {
            Self.log.error("host cache set aside: \(String(describing: error), privacy: .public)") // sec02-allow: HostCacheError is malformed or unsupportedVersion(Int), never host or session text
            let aside = url.appendingPathExtension("corrupt")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: url, to: aside)
            return nil
        }
    }

    func save(_ cache: HostCache) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try cache.encoded().write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try target.setResourceValues(values)
    }
}
