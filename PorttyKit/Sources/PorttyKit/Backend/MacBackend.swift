import Foundation

/// Every Mac interaction goes through this seam: probe, mint a capability, open a stream.
/// `LiveMacBackend` (app target) owns the network; a scripted fake replays fixtures (plan 01-08).
public protocol MacBackend: Sendable {
    func probe() async throws -> MacProbe
    func mintSessionCap(sessionID: String) async throws -> Capability
    func mintDesktopCap() async throws -> Capability
    func openTerminal(sessionID: String, cap: Capability, resume: UInt64?) async throws -> any WireConnection
    func openDesktopSignal(cap: Capability) async throws -> any WireConnection
}

public enum WireMessage: Sendable, Equatable {
    case binary(Data)
    case text(String)
}

public enum WireEvent: Sendable, Equatable {
    case message(WireMessage)
    case closed(code: Int, reason: String)
}

public protocol WireConnection: Sendable {
    var events: AsyncThrowingStream<WireEvent, Error> { get }
    func send(_ message: WireMessage) async throws
    func close() async
}

/// Keys verbatim from ~/dev/portty internal/webserver/server.go sessionMetaItem.
public struct SessionMeta: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let status: String
    public let url: String

    public init(id: String, name: String, status: String, url: String) {
        self.id = id
        self.name = name
        self.status = status
        self.url = url
    }
}

public struct MacProbe: Sendable, Equatable {
    public let sessions: [SessionMeta]
    public let desktopAlways: Bool

    public init(sessions: [SessionMeta], desktopAlways: Bool) {
        self.sessions = sessions
        self.desktopAlways = desktopAlways
    }

    /// `headers` may use any name casing. An empty array is valid (a Mac with nothing shared answers `[]`).
    public static func decode(status: Int, headers: [String: String], body: Data) throws -> MacProbe {
        guard status == 200 else {
            throw MacBackendError.classify(status: status, headers: headers, context: .probe)
        }
        let sessions: [SessionMeta]
        do {
            sessions = try JSONDecoder().decode([SessionMeta].self, from: body)
        } catch {
            throw MacBackendError.malformedResponse("sessions meta is not a JSON array of sessions")
        }
        return MacProbe(sessions: sessions, desktopAlways: header("X-Portty-Desktop", in: headers) == "always")
    }
}

/// A bearer capability. Printing it, in any form, shows only its length.
public struct Capability: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let token: String

    public init(token: String) {
        self.token = token
    }

    public var length: Int { token.count }
    public var description: String { "Capability(length: \(length))" }
    public var debugDescription: String { description }

    private struct Body: Decodable {
        let cap: String
    }

    public static func decode(
        status: Int,
        headers: [String: String],
        body: Data,
        context: MacBackendError.Context
    ) throws -> Capability {
        guard status == 200 else {
            throw MacBackendError.classify(status: status, headers: headers, context: context)
        }
        // The decoder's own error text is dropped on purpose: it must never echo body bytes.
        let decoded: Body
        do {
            decoded = try JSONDecoder().decode(Body.self, from: body)
        } catch {
            throw MacBackendError.malformedResponse("capability response has no cap")
        }
        guard !decoded.cap.isEmpty else {
            throw MacBackendError.malformedResponse("capability response has an empty cap")
        }
        return Capability(token: decoded.cap)
    }
}

public enum MacBackendError: Error, Equatable {
    case otherAccount
    case notPortty(status: Int)
    case macFault
    case notShared
    case desktopOff
    case unsupportedMediaType
    case unexpectedStatus(Int)
    case malformedResponse(String)
    case handshakeRefused(status: Int?, porttyMarker: Bool)
    case unreachable(String)
    case unsupported(String)

    public enum Context: Sendable {
        case probe, sessionCap, desktopCap
    }

    /// X-Portty: 1 marks a response that came from a Portty Mac (internal/tailnet/tailnet.go).
    public static func classify(status: Int, headers: [String: String], context: Context) -> MacBackendError {
        switch status {
        case 403:
            return header("X-Portty", in: headers) == "1" ? .otherAccount : .notPortty(status: 403)
        case 404:
            switch context {
            case .probe: return .notPortty(status: 404)
            case .sessionCap: return .notShared
            case .desktopCap: return .desktopOff
            }
        case 415: return .unsupportedMediaType
        case 503: return .macFault
        default: return .unexpectedStatus(status)
        }
    }
}

private func header(_ name: String, in headers: [String: String]) -> String? {
    headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
}
