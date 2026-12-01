import Foundation
import os
import PorttyKit

/// The Tailscale API client: one of the two files allowed to talk to the network (scripts/check-backend-boundary.sh).
/// Every request is built from `base`, so the credential can reach no host but api.tailscale.com, and never a Mac.
/// Secrets travel only in the Authorization header or the token POST body; logs carry the call name and status only.
struct LiveTailscaleDirectory: TailscaleDirectory {
    fileprivate static let log = Logger(subsystem: "app.portty.mobile", category: "tailscale")
    fileprivate static let base = URL(string: "https://api.tailscale.com")!
    /// Real replies are tens of KB; a hostile reply cannot make the client decode more (T-02-27).
    private static let maximumBodySize = 1 << 20

    private let credential: TailscaleCredential
    private let session: URLSession
    private let tokens: OAuthTokenCache?

    /// `configuration` and `now` exist so tests can install a URLProtocol stub and move time.
    init(credential: TailscaleCredential, configuration: URLSessionConfiguration = .ephemeral, now: @escaping @Sendable () -> Date = Date.init) {
        configuration.timeoutIntervalForRequest = 15
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        self.credential = credential
        self.session = session
        if case .oauthClient(let id, let secret) = credential {
            tokens = OAuthTokenCache(id: id, secret: secret, session: session, now: now)
        } else {
            tokens = nil
        }
    }

    func devices() async throws -> [TailscaleDevice] {
        try TailscaleDeviceList.decode(try await authorizedGET("/api/v2/tailnet/-/devices", call: "devices"))
    }

    func keyExpiry() async throws -> Date? {
        // The id goes into the path, so anything but letters and digits is not a key we can look up.
        guard case .apiKey(let key) = credential, let id = KeyExpiry.apiKeyID(key),
              id.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.alphanumerics.contains($0) }) else { return nil }
        let body = try await authorizedGET("/api/v2/tailnet/-/keys/\(id)", call: "key")
        struct Key: Decodable {
            let expires: Date?
            let invalid: Bool?
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let found = try? decoder.decode(Key.self, from: body) else {
            throw TailscaleDirectoryError.malformed("key response did not decode")
        }
        // The API marks a revoked or expired key `invalid: true` (RESEARCH Pattern 2).
        if found.invalid == true { throw TailscaleDirectoryError.credentialRejected }
        return found.expires
    }

    // MARK: Requests

    private func authorizedGET(_ path: String, call: String) async throws -> Data {
        switch credential {
        case .apiKey(let key):
            return try Self.body(of: await Self.send(Self.get(path, bearer: key), call: call, session: session))
        case .oauthClient:
            guard let tokens else { preconditionFailure("an OAuth client always has a token cache") }
            var reply = try await Self.send(Self.get(path, bearer: await tokens.token()), call: call, session: session)
            // One re-mint and one retry, never a loop (T-02-26).
            if reply.status == 401 {
                reply = try await Self.send(Self.get(path, bearer: await tokens.token(forceRefresh: true)), call: call, session: session)
            }
            return try Self.body(of: reply)
        }
    }

    private static func get(_ path: String, bearer: String) -> URLRequest {
        var request = URLRequest(url: base.appending(path: path))
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        return request
    }

    fileprivate struct Reply {
        let status: Int
        let body: Data
    }

    fileprivate static func send(_ request: URLRequest, call: String, session: URLSession) async throws -> Reply {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            log.info("\(call, privacy: .public) failed")
            throw TailscaleDirectoryError.transient("network failure")
        }
        guard let http = response as? HTTPURLResponse else {
            throw TailscaleDirectoryError.malformed("not an HTTP response")
        }
        log.info("\(call, privacy: .public) status \(http.statusCode)")
        return Reply(status: http.statusCode, body: data)
    }

    /// 401 and 403 are a rejected credential (02-SPIKE-RESULTS A4: a revoked key and a deleted OAuth client both
    /// answer 401, so decide on the status, not the message). 429 and 5xx are transient, never "key expired".
    fileprivate static func body(of reply: Reply) throws -> Data {
        switch reply.status {
        case 200:
            guard reply.body.count <= maximumBodySize else { throw TailscaleDirectoryError.malformed("response too large") }
            return reply.body
        case 401, 403:
            throw TailscaleDirectoryError.credentialRejected
        case 429, 500...599:
            throw TailscaleDirectoryError.transient("server status \(reply.status)")
        default:
            throw TailscaleDirectoryError.malformed("unexpected status \(reply.status)")
        }
    }
}

/// The OAuth access token lives here, in memory only, until a minute before it expires (RESEARCH Pattern 2).
/// Scope `devices:core:read` needs no tag.
private actor OAuthTokenCache {
    private let id: String
    private let secret: String
    private let session: URLSession
    private let now: @Sendable () -> Date
    private var cached: (token: String, refreshAt: Date)?

    init(id: String, secret: String, session: URLSession, now: @escaping @Sendable () -> Date) {
        self.id = id
        self.secret = secret
        self.session = session
        self.now = now
    }

    func token(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh, let cached, now() < cached.refreshAt { return cached.token }
        var request = URLRequest(url: LiveTailscaleDirectory.base.appending(path: "/api/v2/oauth/token"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.form([
            ("client_id", id), ("client_secret", secret), ("grant_type", "client_credentials"), ("scope", "devices:core:read"),
        ])
        let body = try LiveTailscaleDirectory.body(of: await LiveTailscaleDirectory.send(request, call: "oauth-token", session: session))
        struct Token: Decodable {
            let access_token: String
            let expires_in: TimeInterval
        }
        guard let token = try? JSONDecoder().decode(Token.self, from: body), !token.access_token.isEmpty else {
            throw TailscaleDirectoryError.malformed("token response did not decode")
        }
        cached = (token.access_token, now().addingTimeInterval(token.expires_in - 60))
        return token.access_token
    }

    /// application/x-www-form-urlencoded with everything but unreserved characters escaped (a `+` would read as a space).
    private static func form(_ fields: [(String, String)]) -> Data {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return Data(fields.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: unreserved)!)" }.joined(separator: "&").utf8)
    }
}
