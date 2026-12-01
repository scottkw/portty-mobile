import Foundation

/// The raw numbers of a failed network call: the URL error code plus the CFStream error domain and code
/// (`_kCFStreamErrorDomainKey` / `_kCFStreamErrorCodeKey`). Codable because plan 02-06 freezes device shapes
/// as test vectors. It carries no host, URL or token.
public struct NetworkErrorShape: Sendable, Equatable, Codable {
    public let urlErrorCode: Int
    public let streamErrorDomain: Int?
    public let streamErrorCode: Int?

    public init(urlErrorCode: Int, streamErrorDomain: Int? = nil, streamErrorCode: Int? = nil) {
        self.urlErrorCode = urlErrorCode
        self.streamErrorDomain = streamErrorDomain
        self.streamErrorCode = streamErrorCode
    }
}

/// Why a Mac could not be reached. Exactly one kind per failure, so the host list can show a different
/// state for each instead of one generic error.
public enum UnreachableKind: Sendable, Equatable, Hashable {
    case refused, timeout, dns, tls, offline, connectionLost, cancelled
    case other(Int)

    /// Shapes are loopback measurements on macOS 27.2 (02-RESEARCH Pattern 3). The shapes measured on the iPhone
    /// and iPad (DNS -1003 / stream 12:8, timeout -1001 / stream 4:-2102) already fit this table; they are pinned as
    /// test vectors in UnreachableKindTests.deviceShapesMapToExpectedStates.
    public static func classify(_ shape: NetworkErrorShape) -> UnreachableKind {
        let domain = shape.streamErrorDomain
        let code = shape.streamErrorCode
        switch shape.urlErrorCode {
        case -1004: return .refused
        case -1005:
            // Never refused: the 54/61 rows were plain-HTTP loopback, and ECONNRESET is also what an established
            // socket or a stale keep-alive POST gets on a blip (CR-01). An HTTPS refusal is -1004 or -1200/-9816.
            return .connectionLost
        case -1200:
            // CFStream domain 3 is SSL: -9816 is a closed-by-peer handshake, which is what a refused port looks like over HTTPS.
            return domain == 3 && code == -9816 ? .refused : .tls
        case -1206 ... -1201: return .tls
        case -1001: return .timeout
        case -1003, -1006: return .dns
        case -1009: return .offline
        case -999: return .cancelled
        case let other: return .other(other)
        }
    }
}
