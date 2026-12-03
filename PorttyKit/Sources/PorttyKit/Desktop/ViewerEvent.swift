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

/// What each hello grants this viewer: its rights and its caps (a missing field is false).
public struct DesktopRights: Sendable, Equatable {
    public let control: Bool
    public let clipboard: Bool
    public let surface: Bool
    public let unlock: Bool
    public let audio: Bool

    public init(control: Bool, clipboard: Bool, surface: Bool, unlock: Bool, audio: Bool) {
        self.control = control
        self.clipboard = clipboard
        self.surface = surface
        self.unlock = unlock
        self.audio = audio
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
    /// The Mac put this viewer below its quality floor (true) or took it off again (false).
    case quality(slow: Bool)
    /// The page's media-path watcher: ICE stuck after the answer (true), or ICE got going (false).
    case localNetwork(blocked: Bool)
    /// Someone at the Mac holds the input lease (true), or nobody there does (false).
    case control(heldAtMac: Bool)
    /// Unmute played (on), or sound is off: after a mute or a new connection, WebKit refused the play, or there is no
    /// sound to play.
    case sound(on: Bool, refused: Bool, unavailable: Bool)
    /// The hello's rights and caps, once per connection.
    case rights(DesktopRights)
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
            return .picture(try bool(fields["on"]))
        case "quality":
            return .quality(slow: try bool(fields["slow"]))
        case "localNetwork":
            return .localNetwork(blocked: try bool(fields["blocked"]))
        case "control":
            return .control(heldAtMac: try bool(fields["heldAtMac"]))
        case "sound":
            return .sound(
                on: try bool(fields["on"]), refused: try bool(fields["refused"]), unavailable: try bool(fields["unavailable"]))
        case "rights":
            return .rights(DesktopRights(
                control: try bool(fields["control"]), clipboard: try bool(fields["clipboard"]),
                surface: try bool(fields["surface"]), unlock: try bool(fields["unlock"]), audio: try bool(fields["audio"])))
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

    /// JSONSerialization turns 0 and 1 into NSNumbers too: only a JSON boolean passes.
    private static func bool(_ value: Any?) throws(ViewerBridgeError) -> Bool {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { throw .malformed }
        return n.boolValue
    }
}
