import Foundation

/// The page client's connection status (`ClientStatus.kind` in the forked desktopClient.ts).
public enum DesktopPageStatus: Sendable, Equatable {
    case connecting
    case streaming
    case reconnecting
    case unreachable
    case tokenRejected
    case desktopOff
    case otherAccount
    /// A kind this app does not know (guest_final, or one a later Mac adds).
    case unknown(String)

    public init(kind: String) {
        switch kind {
        case "connecting": self = .connecting
        case "streaming": self = .streaming
        case "reconnecting": self = .reconnecting
        case "unreachable": self = .unreachable
        case "token_rejected": self = .tokenRejected
        case "desktop_off": self = .desktopOff
        case "other_account": self = .otherAccount
        default: self = .unknown(kind)
        }
    }
}

/// The Mac's desktop state (the protocol's `state` message, manager.go State), as the page forwards it.
public enum DesktopMacState: Sendable, Equatable {
    case off
    case needsPermission
    case awaitingApproval
    case displayAsleep
    case locked
    case idle
    case streaming
    case capturePaused
    case unknown(String)

    public init(kind: String) {
        switch kind {
        case "off": self = .off
        case "needs_permission": self = .needsPermission
        case "awaiting_approval": self = .awaitingApproval
        case "display_asleep": self = .displayAsleep
        case "locked": self = .locked
        case "idle": self = .idle
        case "streaming": self = .streaming
        case "capture_paused": self = .capturePaused
        default: self = .unknown(kind)
        }
    }
}

/// The page's debug probe (DEBUG builds only): what the web view's WebRTC sees.
public struct ViewerProbe: Decodable, Sendable, Equatable {
    public let secure: Bool
    public let rtc: Bool
    public let h264: Bool
    public let frames: Int

    public init(secure: Bool, rtc: Bool, h264: Bool, frames: Int) {
        self.secure = secure
        self.rtc = rtc
        self.h264 = h264
        self.frames = frames
    }
}

/// A page event (`ViewerInbound.event(name:json:)`), typed. Only these cases drive native state (T-03-08).
public enum ViewerEvent: Sendable, Equatable {
    case status(DesktopPageStatus)
    /// The page decoded a frame of the current stream (true), or lost it (false).
    case picture(Bool)
    /// The page's `play()` was refused; native answers with the play command.
    case needsPlay
    /// The Mac's state message; plan 03-10 consumes `locked`.
    case state(DesktopMacState)
    case probe(ViewerProbe)
    /// An event name this build does not handle. Ignored; its payload is never kept or logged.
    case unknown(String)

    /// Errors never carry the payload.
    public static func decode(name: String, json: String) throws(ViewerBridgeError) -> ViewerEvent {
        let data = Data(json.utf8)
        guard let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw .malformed }
        switch name {
        case "status":
            guard let kind = fields["s"] as? String else { throw .malformed }
            return .status(DesktopPageStatus(kind: kind))
        case "picture":
            // JSONSerialization turns 0 and 1 into NSNumbers too: only a JSON boolean passes.
            guard let on = fields["on"] as? NSNumber, CFGetTypeID(on) == CFBooleanGetTypeID() else { throw .malformed }
            return .picture(on.boolValue)
        case "needsPlay":
            return .needsPlay
        case "state":
            guard let kind = fields["s"] as? String else { throw .malformed }
            return .state(DesktopMacState(kind: kind))
        case "probe":
            guard let probe = try? JSONDecoder().decode(ViewerProbe.self, from: data) else { throw .malformed }
            return .probe(probe)
        default:
            return .unknown(name)
        }
    }
}
