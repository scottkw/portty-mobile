import Foundation

public enum GuestLinkError: Error, Equatable, Sendable {
    case notHTTPS
    case badHost
    case missingPort
    case badPath
    case missingCap
    case malformed
}

/// Someone else's Share Desktop link, as the Mac builds it: `BaseURL() + "/desktop/guest/?cap=" + token`
/// (desktop_share_api.go, server.go BaseURL). The token reaches only the backend's guest calls, through `capability`;
/// printing the link, in any form, shows only its host and port (CONTEXT D-11).
public struct GuestLink: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    public let host: String
    public let port: Int
    private let token: String

    /// Untrusted text from another person, validated before anything is saved or opened (GuestLinkTests tables every rule).
    /// Every check runs on URLComponents' parsed parts, never on a substring of the raw text.
    public static func parse(_ text: String) -> Result<GuestLink, GuestLinkError> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // URLComponents percent-encodes spaces, newlines and non-ASCII instead of failing, so refuse them first.
        guard trimmed.utf8.allSatisfy({ (0x21...0x7E).contains($0) }),
              let parts = URLComponents(string: trimmed), let scheme = parts.scheme, parts.percentEncodedHost != nil,
              parts.user == nil, parts.password == nil, parts.fragment == nil
        else { return .failure(.malformed) }
        guard scheme.lowercased() == "https" else { return .failure(.notHTTPS) }
        // The percent-encoded form, so an escaped character cannot pass as a plain one.
        let host = (parts.percentEncodedHost ?? "").lowercased()
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        // machine.tailnet then the MagicDNS suffix, compared label by label so no MagicDNS literal enters source.
        guard host.utf8.count <= 253, labels.count >= 4, labels.suffix(2) == ["ts", "net"],
              labels.allSatisfy({ (1...63).contains($0.utf8.count) && $0.utf8.allSatisfy(isHostByte) })
        else { return .failure(.badHost) }
        // The Mac always puts its port in the link; a portless one would derive an Origin the Mac refuses.
        guard let port = parts.port, (1...65535).contains(port) else { return .failure(.missingPort) }
        guard parts.path == "/desktop/guest/" || parts.path == "/desktop/guest" else { return .failure(.badPath) }
        let caps = (parts.queryItems ?? []).filter { $0.name == "cap" }
        // Unreserved characters only: the Mac's token alphabet, and URLComponents re-encodes them as encodeURIComponent does.
        guard caps.count == 1, let token = caps[0].value, (1...2048).contains(token.utf8.count),
              token.utf8.allSatisfy(isUnreservedByte)
        else { return .failure(.missingCap) }
        return .success(GuestLink(host: host, port: port, token: token))
    }

    private static func isHostByte(_ byte: UInt8) -> Bool {
        (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte) || byte == 0x2D
    }

    private static func isUnreservedByte(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte)
            || byte == 0x2D || byte == 0x2E || byte == 0x5F || byte == 0x7E
    }

    /// The first DNS label: the Mac's name in the guest's own words.
    public var displayName: String { String(host.prefix { $0 != "." }) }

    /// Byte-exact with the Mac's BaseURL (origin_mw.go compares the Origin header byte for byte).
    public var origin: String { "https://\(host):\(port)" }

    public var signalURL: URL { url(scheme: "wss", path: "/desktop/guest/ws") }
    public var checkURL: URL { url(scheme: "https", path: "/desktop/guest/check") }

    /// For the backend's guest calls only.
    public var capability: Capability { Capability(token: token) }

    public var description: String { "GuestLink(\(host):\(port))" }
    public var debugDescription: String { description }
    /// Reflection and the debugger read the mirror, so it holds no token either.
    public var customMirror: Mirror { Mirror(self, children: ["host": host, "port": port]) }

    private func url(scheme: String, path: String) -> URL {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = host
        parts.port = port
        parts.path = path
        parts.queryItems = [URLQueryItem(name: "cap", value: token)]
        guard let url = parts.url else { preconditionFailure("GuestLink built an invalid URL for path \(path)") }
        return url
    }
}
