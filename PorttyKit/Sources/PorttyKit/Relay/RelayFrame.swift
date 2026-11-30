import Foundation

// The Mac's terminal wire format: internal/relay/protocol.go at tags v2.0.0 and v2.0.1.
// Every frame from a Mac is untrusted: decoders length-check and throw, never default.

public enum ReplayMode: String, Sendable, Decodable {
    case full
    case delta
}

/// JSON payload of a 0x20 frame (protocol.go lines 101-118). Every field is optional on the wire.
/// `offset` is a JSON unsigned integer: a negative, fractional, string or overflowing value throws.
public struct MetaPayload: Sendable, Equatable, Decodable {
    public var viewerCount: Int?
    public var replay: ReplayMode?
    public var offset: UInt64?
    public var pathClick: Bool?
    public var notice: String?

    public init(
        viewerCount: Int? = nil, replay: ReplayMode? = nil, offset: UInt64? = nil,
        pathClick: Bool? = nil, notice: String? = nil
    ) {
        self.viewerCount = viewerCount
        self.replay = replay
        self.offset = offset
        self.pathClick = pathClick
        self.notice = notice
    }
}

public enum RelayDecodeError: Error, Equatable, Sendable {
    case empty
    case truncated(type: UInt8)
    case badMeta(String)
    case badTitle
    case badGrid
}

/// A frame the Mac sends on the terminal WebSocket; the first byte is the type.
public enum ServerFrame: Sendable, Equatable {
    /// Sanity bound on a host grid, per axis. The Mac itself clamps to 500x200 (hub.go MaxGridCols/Rows);
    /// 1000 matches its handoff bound and keeps a hostile Mac from driving SwiftTerm to a huge allocation.
    public static let maxGridDimension: UInt16 = 1000

    case output(Data)
    case grid(cols: UInt16, rows: UInt16)
    case title(String)
    case pong
    case meta(MetaPayload)
    case preview(Data)
    case unknown(type: UInt8, payload: Data)

    public static func decode(_ frame: Data) throws -> ServerFrame {
        guard let type = frame.first else { throw RelayDecodeError.empty }
        let payload = Data(frame.dropFirst())
        switch type {
        case 0x01:
            return .output(payload)
        case 0x02:
            // MakeResizeFrame, protocol.go lines 64-70: big-endian cols then rows.
            guard payload.count >= 4 else { throw RelayDecodeError.truncated(type: type) }
            let b = [UInt8](payload.prefix(4))
            let cols = UInt16(b[0]) << 8 | UInt16(b[1]), rows = UInt16(b[2]) << 8 | UInt16(b[3])
            guard (1...maxGridDimension).contains(cols), (1...maxGridDimension).contains(rows) else {
                throw RelayDecodeError.badGrid
            }
            return .grid(cols: cols, rows: rows)
        case 0x03:
            guard let text = String(data: payload, encoding: .utf8) else { throw RelayDecodeError.badTitle }
            return .title(text)
        case 0x04:
            return .pong
        case 0x20:
            do {
                return .meta(try JSONDecoder().decode(MetaPayload.self, from: payload))
            } catch {
                throw RelayDecodeError.badMeta(String(describing: error))
            }
        case 0x21:
            return .preview(payload)
        default:
            return .unknown(type: type, payload: payload)
        }
    }
}

/// Frames a client sends (protocol.go lines 72-88 and 141).
public enum ClientFrame {
    /// Largest payload one input frame may carry; a larger frame closes the socket.
    public static let maxInputPayload = 32767

    public static let ping = Data([0x12])

    /// Splits `bytes` into 0x10 frames of at most `maxInputPayload` payload bytes.
    public static func input(_ bytes: Data) -> [Data] {
        var frames: [Data] = []
        var start = bytes.startIndex
        while start < bytes.endIndex {
            let end = bytes.index(start, offsetBy: maxInputPayload, limitedBy: bytes.endIndex) ?? bytes.endIndex
            frames.append(Data([0x10]) + bytes[start..<end])
            start = end
        }
        return frames
    }

    /// Reports this viewer's size without taking the grid.
    public static func reportResize(cols: UInt16, rows: UInt16) -> Data {
        Data([0x11, UInt8(cols >> 8), UInt8(cols & 0xFF), UInt8(rows >> 8), UInt8(rows & 0xFF)])
    }

    /// Same as `reportResize` plus ResizeClaim (bit 0 of payload byte 4): the user's size change takes the grid.
    public static func claimResize(cols: UInt16, rows: UInt16) -> Data {
        reportResize(cols: cols, rows: rows) + Data([0x01])
    }
}
