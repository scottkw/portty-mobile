import Foundation
import os
import PorttyKit

/// The only file that talks to the network (plan 01-08 adds the CI gate for that rule).
struct LiveMacBackend: MacBackend {
    private static let log = Logger(subsystem: "app.portty.mobile", category: "backend")

    let host: MacHost
    private let session: URLSession

    init(host: MacHost) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        self.host = host
        self.session = URLSession(configuration: config)
    }

    func probe() async throws -> MacProbe {
        Self.log.info("probe \(host.fqdn, privacy: .private)")
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(from: host.httpsURL(path: "/api/sessions/meta"))
        } catch let error as URLError {
            throw MacBackendError.unreachable(Self.codeName(error.code))
        }
        guard let http = response as? HTTPURLResponse else {
            throw MacBackendError.malformedResponse("not an HTTP response")
        }
        var headers: [String: String] = [:]
        for case let (name as String, value as String) in http.allHeaderFields {
            headers[name] = value
        }
        return try MacProbe.decode(status: http.statusCode, headers: headers, body: data)
    }

    func mintSessionCap(sessionID: String) async throws -> Capability {
        throw MacBackendError.unsupported("mintSessionCap")
    }

    func mintDesktopCap() async throws -> Capability {
        throw MacBackendError.unsupported("mintDesktopCap")
    }

    func openTerminal(sessionID: String, cap: Capability, resume: UInt64?) async throws -> any WireConnection {
        throw MacBackendError.unsupported("openTerminal")
    }

    func openDesktopSignal(cap: Capability) async throws -> any WireConnection {
        throw MacBackendError.unsupported("openDesktopSignal")
    }

    private static func codeName(_ code: URLError.Code) -> String {
        switch code {
        case .timedOut: "timedOut"
        case .cannotConnectToHost: "cannotConnectToHost"
        case .cannotFindHost: "cannotFindHost"
        case .secureConnectionFailed: "secureConnectionFailed"
        case .notConnectedToInternet: "notConnectedToInternet"
        case .networkConnectionLost: "networkConnectionLost"
        case .dnsLookupFailed: "dnsLookupFailed"
        case .cancelled: "cancelled"
        default: "code\(code.rawValue)"
        }
    }
}
