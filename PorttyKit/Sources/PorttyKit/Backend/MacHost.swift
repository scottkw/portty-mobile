import Foundation

public enum MacHostError: Error, Equatable {
    case empty
    case invalid(String)
}

/// A Mac's MagicDNS name. `origin` must stay byte-exact with the Mac's BaseURL
/// (internal/webserver/origin_mw.go compares the Origin header byte for byte).
public struct MacHost: Sendable, Hashable {
    public static let port = 7444

    public let fqdn: String

    public init(_ raw: String) throws {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name.isEmpty { throw MacHostError.empty }
        // `tailscale status` DNSName ends with a dot.
        if name.hasSuffix(".") { name.removeLast() }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-.")
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard name.allSatisfy(allowed.contains), labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }) else {
            throw MacHostError.invalid(raw)
        }
        fqdn = name
    }

    public var origin: String { "https://\(fqdn):\(Self.port)" }

    public func httpsURL(path: String, query: [URLQueryItem] = []) -> URL {
        url(scheme: "https", path: path, query: query)
    }

    public func webSocketURL(path: String, query: [URLQueryItem]) -> URL {
        url(scheme: "wss", path: path, query: query)
    }

    private func url(scheme: String, path: String, query: [URLQueryItem]) -> URL {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = fqdn
        parts.port = Self.port
        parts.path = path
        if !query.isEmpty { parts.queryItems = query }
        guard let url = parts.url else { preconditionFailure("MacHost built an invalid URL for path \(path)") }
        return url
    }
}
