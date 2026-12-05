import Foundation

/// Every Mac interaction goes through this seam: probe, mint a capability, open a stream.
/// `LiveMacBackend` (app target) owns the network; a scripted fake replays fixtures (plan 01-08).
public protocol MacBackend: Sendable {
    func probe() async throws -> MacProbe
    func mintSessionCap(sessionID: String) async throws -> Capability
    func mintDesktopCap() async throws -> Capability
    func openTerminal(sessionID: String, cap: Capability, resume: UInt64?) async throws -> any WireConnection
    func openDesktopSignal(cap: Capability) async throws -> any WireConnection
    /// Read-only state of one session, read with the capability minted for this connect.
    func sessionInfo(sessionID: String, cap: Capability) async throws -> SessionInfo
    /// The Mac's terminal font, or nil when the Mac sends none or an invalid one (the app keeps its default).
    func pluginConfig(cap: Capability) async throws -> TerminalFont?
    /// Someone else's Mac: opens `/desktop/guest/ws` with the link's own token and its link-derived Origin. Nothing is minted.
    func openGuestSignal(link: GuestLink) async throws -> any WireConnection
    /// The guest page's `/desktop/guest/check`, called natively (the fork has no fetch of its own).
    func guestCheck(link: GuestLink) async throws -> GuestCheckResult
}

/// Defaults let conformers written before these calls existed compile. They throw rather than
/// return a value, so a missing implementation fails loudly.
public extension MacBackend {
    func sessionInfo(sessionID: String, cap: Capability) async throws -> SessionInfo {
        throw MacBackendError.unsupported("sessionInfo")
    }

    func pluginConfig(cap: Capability) async throws -> TerminalFont? {
        throw MacBackendError.unsupported("pluginConfig")
    }

    func openGuestSignal(link: GuestLink) async throws -> any WireConnection {
        throw MacBackendError.unsupported("openGuestSignal")
    }

    func guestCheck(link: GuestLink) async throws -> GuestCheckResult {
        throw MacBackendError.unsupported("guestCheck")
    }
}

/// `/desktop/guest/check` answers (desktop_guest_routes.go): 204, 401 or 410, 403, 429, anything else.
public enum GuestCheckResult: Sendable, Equatable {
    case ok
    case linkInvalid(status: Int)
    case refused
    case full
    case other(status: Int)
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

/// GET /api/sessions/{id}/info (server.go sessionListItem). `perms` is the verified capability's permissions.
public struct SessionInfo: Sendable, Equatable {
    public let id: String
    public let name: String
    public let status: String
    public let hostname: String
    public let perms: String?

    public init(id: String, name: String, status: String, hostname: String, perms: String? = nil) {
        self.id = id
        self.name = name
        self.status = status
        self.hostname = hostname
        self.perms = perms
    }

    /// Same rule as the Mac's web viewer (App.tsx:995): anything without "write" is read-only, and so is a
    /// missing perms.
    public var isReadOnly: Bool {
        guard let perms else { return true }
        return !perms.split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == "write" }
    }

    private struct Body: Decodable {
        let id: String
        let name: String
        let status: String
        let hostname: String
        let perms: String?
    }

    public static func decode(status: Int, headers: [String: String], body: Data) throws -> SessionInfo {
        guard status == 200 else {
            throw MacBackendError.classify(status: status, headers: headers, context: .sessionCap)
        }
        // The decoder's own error text is dropped on purpose: it must never echo body bytes.
        let decoded: Body
        do {
            decoded = try JSONDecoder().decode(Body.self, from: body)
        } catch {
            throw MacBackendError.malformedResponse("session info is missing a required key")
        }
        return SessionInfo(id: decoded.id, name: decoded.name, status: decoded.status, hostname: decoded.hostname, perms: decoded.perms)
    }
}

/// The Mac's Terminal Font setting from /api/plugin-config. An empty family means the app's default stack.
public struct TerminalFont: Sendable, Equatable {
    public let family: String
    public let size: Int

    public init(family: String, size: Int) {
        self.family = family
        self.size = size
    }

    /// Port of terminalFont.ts parseTerminalFont and isSafeFamily. Any violation is nil, which is the Mac's
    /// own defined fallback, so nothing is thrown.
    public static func parse(pluginConfig body: Data) -> TerminalFont? {
        guard let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let object = root["terminalFont"] as? [String: Any],
              let rawFamily = object["family"] as? String,
              let number = object["size"] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        let family = rawFamily.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSafeFamily(family) else { return nil }
        // JS Number.isInteger accepts 13.0, so an integral double passes.
        let size = number.doubleValue
        guard size == size.rounded(), (6...32).contains(size) else { return nil }
        return TerminalFont(family: family, size: Int(size))
    }

    public static func decodePluginConfig(status: Int, headers: [String: String], body: Data) throws -> TerminalFont? {
        guard status == 200 else {
            throw MacBackendError.classify(status: status, headers: headers, context: .sessionCap)
        }
        guard (try? JSONSerialization.jsonObject(with: body)) is [String: Any] else {
            throw MacBackendError.malformedResponse("plugin config is not a JSON object")
        }
        return parse(pluginConfig: body)
    }

    /// Nothing that could escape the double-quoted family in a font string: at most 64 scalars, and none of
    /// " ' ; { } \ or a C0/C1 control character.
    private static func isSafeFamily(_ family: String) -> Bool {
        let scalars = family.unicodeScalars
        guard scalars.count <= 64 else { return false }
        return !scalars.contains { scalar in
            switch scalar.value {
            case 0x22, 0x27, 0x3B, 0x7B, 0x7D, 0x5C, 0x00...0x1F, 0x7F...0x9F: true
            default: false
            }
        }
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
    case unreachable(UnreachableKind)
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
