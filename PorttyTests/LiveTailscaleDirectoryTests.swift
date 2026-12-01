import Foundation
import os
import PorttyKit
import Testing
@testable import Portty

/// Serialized: every test shares the one stub queue.
@Suite("LiveTailscaleDirectoryTests", .serialized)
struct LiveTailscaleDirectoryTests {
    // Fake, format-only values. The real ones never leave the device's Keychain.
    static let apiKey = "tskey-api-kTEST1CNTRL-fakesecretfakesecret0123"
    static let clientID = "kTESTclient"
    static let clientSecret = "tskey-client-kTESTclient-fake+secret/value"
    static let secrets = [apiKey, clientSecret, "fakeaccesstoken1", "fakeaccesstoken2"]

    // Statuses copied from PorttyKit/Tests/PorttyKitTests/Fixtures/tailscale/rejected.json (device spike, 2026-12-01):
    // a deleted OAuth client gets 401 from the token endpoint, a revoked API key gets 401 from devices.
    static let deletedClientTokenStatus = 401
    static let revokedKeyDevicesStatus = 401
    static let rejectedBody = #"{"message":"API token invalid"}"#

    static let devicesBody = #"{"devices":[{"name":"mac-1.tailnet.invalid","os":"macOS","connectedToControl":true},{"name":"phone-1.tailnet.invalid","os":"iOS"}]}"#
    static func tokenBody(_ token: String) -> String {
        #"{"access_token":"\#(token)","expires_in":3600,"scope":"devices:core:read","token_type":"Bearer"}"#
    }
    static let keyBody = #"{"created":"2026-12-01T05:15:50Z","expires":"2026-12-08T05:15:50Z","id":"kTEST1CNTRL","keyType":"api"}"#

    let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))

    init() { StubURLProtocol.reset() }

    private func directory(_ credential: TailscaleCredential) -> LiveTailscaleDirectory {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let clock = clock
        return LiveTailscaleDirectory(credential: credential, configuration: configuration, now: { clock.withLock { $0 } })
    }

    private var oauth: LiveTailscaleDirectory { directory(.oauthClient(id: Self.clientID, secret: Self.clientSecret)) }

    private func advance(_ seconds: TimeInterval) { clock.withLock { $0 += seconds } }

    /// Every request went to api.tailscale.com and no URL carries a secret (prohibition, T-02-23).
    private func expectOnlyTailscaleHost() {
        for request in StubURLProtocol.requests {
            #expect(request.url?.host == "api.tailscale.com")
            #expect(request.url?.scheme == "https")
            let url = request.url?.absoluteString ?? ""
            for secret in Self.secrets { #expect(!url.contains(secret)) }
        }
    }

    private func expectError(_ expected: TailscaleDirectoryError, _ body: () async throws -> Void) async {
        do {
            try await body()
            Issue.record("expected \(expected)")
        } catch let error as TailscaleDirectoryError {
            switch (expected, error) {
            case (.credentialRejected, .credentialRejected), (.transient, .transient), (.malformed, .malformed): break
            default: Issue.record("expected \(expected), got \(error)")
            }
        } catch {
            Issue.record("unexpected error type \(error)")
        }
    }

    // MARK: API key

    @Test func apiKeyListsDevicesWithBearer() async throws {
        StubURLProtocol.enqueue(.http(200, Self.devicesBody))
        let devices = try await directory(.apiKey(Self.apiKey)).devices()
        #expect(devices.map(\.name) == ["mac-1.tailnet.invalid", "phone-1.tailnet.invalid"])
        let requests = StubURLProtocol.requests
        #expect(requests.count == 1)
        #expect(requests.first?.httpMethod == "GET")
        #expect(requests.first?.url?.absoluteString == "https://api.tailscale.com/api/v2/tailnet/-/devices")
        #expect(requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.apiKey)")
        expectOnlyTailscaleHost()
    }

    // MARK: OAuth client

    @Test func oauthMintsOnceThenReusesTheToken() async throws {
        StubURLProtocol.enqueue(.http(200, Self.tokenBody("fakeaccesstoken1")), .http(200, Self.devicesBody), .http(200, Self.devicesBody))
        let directory = oauth
        _ = try await directory.devices()
        advance(600)
        _ = try await directory.devices()

        let requests = StubURLProtocol.requests
        #expect(requests.map(\.httpMethod) == ["POST", "GET", "GET"])
        let mint = try #require(requests.first)
        #expect(mint.url?.absoluteString == "https://api.tailscale.com/api/v2/oauth/token")
        #expect(mint.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        let form = StubURLProtocol.formFields(of: mint)
        #expect(form["client_id"] == Self.clientID)
        #expect(form["client_secret"] == Self.clientSecret)
        #expect(form["grant_type"] == "client_credentials")
        #expect(form["scope"] == "devices:core:read")
        #expect(requests.dropFirst().allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer fakeaccesstoken1" })
        expectOnlyTailscaleHost()
    }

    @Test func oauthRemintsAMinuteBeforeExpiry() async throws {
        StubURLProtocol.enqueue(
            .http(200, Self.tokenBody("fakeaccesstoken1")), .http(200, Self.devicesBody),
            .http(200, Self.tokenBody("fakeaccesstoken2")), .http(200, Self.devicesBody))
        let directory = oauth
        _ = try await directory.devices()
        advance(3600 - 59)
        _ = try await directory.devices()

        let requests = StubURLProtocol.requests
        #expect(requests.map(\.httpMethod) == ["POST", "GET", "POST", "GET"])
        #expect(requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer fakeaccesstoken2")
        expectOnlyTailscaleHost()
    }

    @Test func oauth401RemintsOnceAndRetriesOnce() async throws {
        StubURLProtocol.enqueue(
            .http(200, Self.tokenBody("fakeaccesstoken1")), .http(401, Self.rejectedBody),
            .http(200, Self.tokenBody("fakeaccesstoken2")), .http(200, Self.devicesBody))
        let devices = try await oauth.devices()
        #expect(devices.count == 2)
        let requests = StubURLProtocol.requests
        #expect(requests.map(\.httpMethod) == ["POST", "GET", "POST", "GET"])
        #expect(requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer fakeaccesstoken2")
        expectOnlyTailscaleHost()
    }

    @Test func oauthSecond401IsRejectedWithoutAThirdTry() async {
        StubURLProtocol.enqueue(
            .http(200, Self.tokenBody("fakeaccesstoken1")), .http(401, Self.rejectedBody),
            .http(200, Self.tokenBody("fakeaccesstoken2")), .http(401, Self.rejectedBody))
        await expectError(.credentialRejected) { _ = try await oauth.devices() }
        #expect(StubURLProtocol.requests.count == 4)
        expectOnlyTailscaleHost()
    }

    @Test func deletedOAuthClientIsRejected() async {
        StubURLProtocol.enqueue(.http(Self.deletedClientTokenStatus, Self.rejectedBody))
        await expectError(.credentialRejected) { _ = try await oauth.devices() }
        #expect(StubURLProtocol.requests.count == 1)
        expectOnlyTailscaleHost()
    }

    @Test func tokenEndpointOutageIsTransient() async {
        StubURLProtocol.enqueue(.http(503, "{}"))
        await expectError(.transient("")) { _ = try await oauth.devices() }
        expectOnlyTailscaleHost()
    }

    // MARK: Classification

    @Test(arguments: [revokedKeyDevicesStatus, 401, 403])
    func rejectedStatusesOnDevices(status: Int) async {
        StubURLProtocol.enqueue(.http(status, Self.rejectedBody))
        await expectError(.credentialRejected) { _ = try await directory(.apiKey(Self.apiKey)).devices() }
        expectOnlyTailscaleHost()
    }

    @Test(arguments: [429, 500, 503])
    func serverTroubleIsTransient(status: Int) async {
        StubURLProtocol.enqueue(.http(status, "{}"))
        await expectError(.transient("")) { _ = try await directory(.apiKey(Self.apiKey)).devices() }
        expectOnlyTailscaleHost()
    }

    @Test(arguments: [URLError.Code.timedOut, .notConnectedToInternet, .cannotFindHost])
    func networkFailureIsTransient(code: URLError.Code) async {
        StubURLProtocol.enqueue(.failure(code))
        await expectError(.transient("")) { _ = try await directory(.apiKey(Self.apiKey)).devices() }
        expectOnlyTailscaleHost()
    }

    @Test func bodyThatIsNotADeviceListIsMalformed() async {
        StubURLProtocol.enqueue(.http(200, #"{"nope":1}"#))
        await expectError(.malformed("")) { _ = try await directory(.apiKey(Self.apiKey)).devices() }
    }

    @Test func bodyOverOneMebibyteIsMalformed() async {
        let padding = String(repeating: " ", count: 1 << 20)
        StubURLProtocol.enqueue(.http(200, Self.devicesBody + padding))
        await expectError(.malformed("")) { _ = try await directory(.apiKey(Self.apiKey)).devices() }
    }

    // MARK: Key expiry

    @Test func keyExpiryReadsTheKeysOwnExpiry() async throws {
        StubURLProtocol.enqueue(.http(200, Self.keyBody))
        let expiry = try await directory(.apiKey(Self.apiKey)).keyExpiry()
        #expect(expiry == ISO8601DateFormatter().date(from: "2026-12-08T05:15:50Z"))
        let request = try #require(StubURLProtocol.requests.first)
        #expect(request.url?.absoluteString == "https://api.tailscale.com/api/v2/tailnet/-/keys/kTEST1CNTRL")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.apiKey)")
        expectOnlyTailscaleHost()
    }

    @Test func invalidKeyIsRejected() async {
        StubURLProtocol.enqueue(.http(200, #"{"expires":"2026-12-08T05:15:50Z","id":"kTEST1CNTRL","invalid":true}"#))
        await expectError(.credentialRejected) { _ = try await directory(.apiKey(Self.apiKey)).keyExpiry() }
    }

    @Test(arguments: ["not-a-key", "tskey-auth-kX-y", "tskey-api-k/../x-y"])
    func unparseableKeyHasNoExpiryAndSendsNothing(key: String) async throws {
        #expect(try await directory(.apiKey(key)).keyExpiry() == nil)
        #expect(StubURLProtocol.requests.isEmpty)
    }

    @Test func oauthClientHasNoExpiryAndSendsNothing() async throws {
        #expect(try await oauth.keyExpiry() == nil)
        #expect(StubURLProtocol.requests.isEmpty)
    }
}

/// Canned responses in order, and a log of every request. Installed through the session configuration only.
final class StubURLProtocol: URLProtocol {
    enum Canned: Sendable {
        case http(Int, String)
        case failure(URLError.Code)
    }

    private struct State {
        var queue: [Canned] = []
        var requests: [URLRequest] = []
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func reset() { state.withLock { $0 = State() } }
    static func enqueue(_ canned: Canned...) { state.withLock { $0.queue += canned } }
    static var requests: [URLRequest] { state.withLock { $0.requests } }

    /// URLProtocol sees the body as a stream, not `httpBody`.
    static func formFields(of request: URLRequest) -> [String: String] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
        }
        var fields: [String: String] = [:]
        for pair in String(decoding: data, as: UTF8.self).split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? "" }
            if parts.count == 2 { fields[parts[0]] = parts[1] }
        }
        return fields
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = request
        let next: Canned? = Self.state.withLock { state in
            state.requests.append(request)
            return state.queue.isEmpty ? nil : state.queue.removeFirst()
        }
        switch next {
        case .http(let status, let body):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case nil:
            Issue.record("unexpected request \(request.httpMethod ?? "") \(request.url?.path ?? "")")
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
        }
    }

    override func stopLoading() {}
}
