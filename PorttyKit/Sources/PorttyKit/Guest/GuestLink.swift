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

    /// Plan 05-15 completes and tables every rejection rule; this accepts the Mac's own shape and rejects the rest.
    public static func parse(_ text: String) -> Result<GuestLink, GuestLinkError> {
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.user == nil, parts.password == nil, let scheme = parts.scheme
        else { return .failure(.malformed) }
        guard scheme.lowercased() == "https" else { return .failure(.notHTTPS) }
        let host = (parts.host ?? "").lowercased()
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        // machine.tailnet then the MagicDNS suffix, compared label by label so no MagicDNS literal enters source.
        guard labels.count >= 4, labels.suffix(2) == ["ts", "net"],
              labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy(allowed.contains) })
        else { return .failure(.badHost) }
        // The Mac always puts its port in the link; a portless one would derive an Origin the Mac refuses.
        guard let port = parts.port, (1...65535).contains(port) else { return .failure(.missingPort) }
        guard parts.path == "/desktop/guest/" || parts.path == "/desktop/guest" else { return .failure(.badPath) }
        let caps = (parts.queryItems ?? []).filter { $0.name == "cap" }
        guard caps.count == 1, let token = caps[0].value, !token.isEmpty else { return .failure(.missingCap) }
        return .success(GuestLink(host: host, port: port, token: token))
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
