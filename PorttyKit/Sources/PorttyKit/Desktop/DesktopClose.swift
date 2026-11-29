import Foundation

/// WebSocket close codes of the Mac's /desktop/ws. 4401, 4410 and 4429 are manager.go lines 52-54; 4430-4434
/// are the guest closes in signal-guest-v1.jsonl (desktopClient.ts GUEST_CLOSE). 1002 is websocket.StatusProtocolError,
/// which `reject` sends with the error code as the reason; only reason "version" is a protocol version mismatch.
public enum DesktopClose: Sendable, Equatable {
    case protocolVersion
    case tokenRejected
    case desktopOff
    case full
    case denied
    case admitTimeout
    case revoked
    case shareEnded
    case replaced
    case other(code: Int, reason: String)

    public init(code: Int, reason: String) {
        switch code {
        case 1002 where reason == "version": self = .protocolVersion
        case 4401: self = .tokenRejected
        case 4410: self = .desktopOff
        case 4429: self = .full
        case 4430: self = .denied
        case 4431: self = .admitTimeout
        case 4432: self = .revoked
        case 4433: self = .shareEnded
        case 4434: self = .replaced
        default: self = .other(code: code, reason: reason)
        }
    }
}
