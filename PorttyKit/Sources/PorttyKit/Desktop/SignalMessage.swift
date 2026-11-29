import Foundation

// The Mac's desktop signalling messages: internal/desktop/manager.go (hello, offer, answer, state, size, ping,
// pong, error), surface.go, clipboard.go, unlock.go, lease.go, quality.go and guest_viewer.go at tags v2.0.0 and
// v2.0.1. Every message from a Mac is untrusted: a recognised type with a missing or mistyped required key
// throws, an unrecognised type becomes `.unknown` (the Mac may add types), and nothing is defaulted.
// Optional keys are the Go `omitempty` fields; they are encoded only when present.

public enum SignalMessage: Sendable, Equatable, Codable {
    case hello(Hello)
    case surfaces(Surfaces)
    case select(Select)
    case surface(SurfaceChange)
    case selectFailed(Code)
    case clipGet(ClipGet)
    case clipPut(ClipChunk)
    case clipData(ClipChunk)
    case clipResult(ClipResult)
    case state(DesktopState)
    case quality(Quality)
    case unlock(Unlock)
    case admission(Admission)
    case rights(Rights)
    case lease(Lease)
    case offer(SDP)
    case answer(SDP)
    case ping(Echo)
    case pong(Echo)
    case size(Size)
    case error(Code)
    /// A type this client does not know; its other keys are not kept, so it does not round-trip.
    case unknown(type: String)

    public struct SurfaceDisplay: Sendable, Equatable, Codable {
        public var id: UInt32
        public var name: String
        public var w: Int
        public var h: Int
        public var main: Bool
    }

    public struct SurfaceWindow: Sendable, Equatable, Codable {
        public var id: UInt32
        public var app: String
        public var title: String
        public var name: String
    }

    /// The viewer's request carries no keys; the Mac's answer carries displays and windows, or only `error`.
    public struct Surfaces: Sendable, Equatable, Codable {
        public var displays: [SurfaceDisplay]?
        public var windows: [SurfaceWindow]?
        public var error: String?
    }

    /// kind is "display" or "window"; id 0 is the main display.
    public struct Select: Sendable, Equatable, Codable {
        public var kind: String
        public var id: UInt32
    }

    public struct SurfaceChange: Sendable, Equatable, Codable {
        public var e: UInt32
        public var kind: String
        public var id: UInt32
        public var name: String
        public var w: Int
        public var h: Int
        public var reason: String
    }

    /// select_failed and error both carry just a code string.
    public struct Code: Sendable, Equatable, Codable {
        public var code: String
    }

    public struct ClipGet: Sendable, Equatable, Codable {
        public var xid: String
    }

    /// clip_put (viewer to Mac) and clip_data (Mac to viewer): chunk `seq` of `total` of a `len`-byte text.
    public struct ClipChunk: Sendable, Equatable, Codable {
        public var xid: String
        public var seq: Int
        public var total: Int
        public var len: Int
        public var text: String
    }

    public struct ClipResult: Sendable, Equatable, Codable {
        public var xid: String
        public var outcome: String
    }

    /// `state` stays a string: the Mac's state enum (manager.go lines 66-74) may grow.
    public struct DesktopState: Sendable, Equatable, Codable {
        public var state: String
        public var viewers: Int
        public var locked: Bool
        public var audio: String?
    }

    public struct Quality: Sendable, Equatable, Codable {
        public var slow: Bool
    }

    public struct Unlock: Sendable, Equatable, Codable {
        public var state: String
        public var failures: Int
        public var waitMs: Int?
        public var reason: String?
        public var byPortty: Bool?

        enum CodingKeys: String, CodingKey {
            case state, failures, reason
            case waitMs = "wait_ms"
            case byPortty = "by_portty"
        }
    }

    public struct Admission: Sendable, Equatable, Codable {
        public var state: String
    }

    public struct Rights: Sendable, Equatable, Codable {
        public var rights: [String: Bool]
    }

    public struct Lease: Sendable, Equatable, Codable {
        public var state: String
        public var name: String?
    }

    /// offer and answer both carry just an SDP.
    public struct SDP: Sendable, Equatable, Codable {
        public var sdp: String
    }

    /// ping and pong: the pong echoes the ping's n.
    public struct Echo: Sendable, Equatable, Codable {
        public var n: Int
    }

    public struct Size: Sendable, Equatable, Codable {
        public var w: Int
        public var h: Int
    }

    private enum TypeKey: String, CodingKey { case type }

    public static func decode(text: String) throws -> SignalMessage {
        try JSONDecoder().decode(SignalMessage.self, from: Data(text.utf8))
    }

    public func encodedText() throws -> String {
        String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
    }

    public init(from decoder: any Decoder) throws {
        let type = try decoder.container(keyedBy: TypeKey.self).decode(String.self, forKey: .type)
        switch type {
        case "hello": self = .hello(try Hello(from: decoder))
        case "surfaces": self = .surfaces(try Surfaces(from: decoder))
        case "select": self = .select(try Select(from: decoder))
        case "surface": self = .surface(try SurfaceChange(from: decoder))
        case "select_failed": self = .selectFailed(try Code(from: decoder))
        case "clip_get": self = .clipGet(try ClipGet(from: decoder))
        case "clip_put": self = .clipPut(try ClipChunk(from: decoder))
        case "clip_data": self = .clipData(try ClipChunk(from: decoder))
        case "clip_result": self = .clipResult(try ClipResult(from: decoder))
        case "state": self = .state(try DesktopState(from: decoder))
        case "quality": self = .quality(try Quality(from: decoder))
        case "unlock": self = .unlock(try Unlock(from: decoder))
        case "admission": self = .admission(try Admission(from: decoder))
        case "rights": self = .rights(try Rights(from: decoder))
        case "lease": self = .lease(try Lease(from: decoder))
        case "offer": self = .offer(try SDP(from: decoder))
        case "answer": self = .answer(try SDP(from: decoder))
        case "ping": self = .ping(try Echo(from: decoder))
        case "pong": self = .pong(try Echo(from: decoder))
        case "size": self = .size(try Size(from: decoder))
        case "error": self = .error(try Code(from: decoder))
        default: self = .unknown(type: type)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        let (type, payload): (String, (any Encodable)?) =
            switch self {
            case .hello(let p): ("hello", p)
            case .surfaces(let p): ("surfaces", p)
            case .select(let p): ("select", p)
            case .surface(let p): ("surface", p)
            case .selectFailed(let p): ("select_failed", p)
            case .clipGet(let p): ("clip_get", p)
            case .clipPut(let p): ("clip_put", p)
            case .clipData(let p): ("clip_data", p)
            case .clipResult(let p): ("clip_result", p)
            case .state(let p): ("state", p)
            case .quality(let p): ("quality", p)
            case .unlock(let p): ("unlock", p)
            case .admission(let p): ("admission", p)
            case .rights(let p): ("rights", p)
            case .lease(let p): ("lease", p)
            case .offer(let p): ("offer", p)
            case .answer(let p): ("answer", p)
            case .ping(let p): ("ping", p)
            case .pong(let p): ("pong", p)
            case .size(let p): ("size", p)
            case .error(let p): ("error", p)
            case .unknown(let type): (type, nil)
            }
        var container = encoder.container(keyedBy: TypeKey.self)
        try container.encode(type, forKey: .type)
        // Same keyed container: the payload's keys land next to "type".
        try payload?.encode(to: encoder)
    }
}

/// hello (manager.go msgHello, lines 113-123). The viewer sends v and caps; the Mac answers with viewer, rights
/// and, on an own-account link, version as well.
public struct Hello: Sendable, Equatable, Codable {
    public var v: Int
    public var caps: [String: Int]
    public var viewer: String?
    public var rights: [String: Bool]?
    public var version: String?

    public init(
        v: Int, caps: [String: Int], viewer: String? = nil, rights: [String: Bool]? = nil, version: String? = nil
    ) {
        self.v = v
        self.caps = caps
        self.viewer = viewer
        self.rights = rights
        self.version = version
    }

    public enum ValidationError: Error, Equatable, Sendable {
        case versionMismatch(Int)
        case badViewerID(String?)
    }

    /// manager.go ProtocolVersion (line 48) is 1; the viewer id is `hex.EncodeToString` of 8 random bytes.
    /// The signalling hello fails hard on either mismatch.
    public func validatedServerHello() throws -> Hello {
        guard v == 1 else { throw ValidationError.versionMismatch(v) }
        guard let viewer, viewer.utf8.count == 16, viewer.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) })
        else { throw ValidationError.badViewerID(viewer) }
        return self
    }
}
