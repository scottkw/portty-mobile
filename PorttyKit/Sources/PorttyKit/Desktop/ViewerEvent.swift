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
    /// A kind this app does not know (one a later Mac adds). guest_final decodes as ViewerEvent.guestFinal.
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
    /// The Mac's reported shortcut map (hello `shortcuts`), nil when the hello has none.
    public let shortcuts: [String: HostShortcut]?

    public init(
        control: Bool, clipboard: Bool, surface: Bool, unlock: Bool, audio: Bool, shortcuts: [String: HostShortcut]? = nil
    ) {
        self.control = control
        self.clipboard = clipboard
        self.surface = surface
        self.unlock = unlock
        self.audio = audio
        self.shortcuts = shortcuts
    }
}

public enum DesktopSurfaceKind: String, Sendable, Equatable {
    case display
    case window
}

/// What the Mac now shows (the protocol's `surface` message). `name` is cleaned (DesktopBarAvailability.cleanName).
public struct DesktopSurface: Sendable, Equatable {
    /// Why the Mac moved to this surface on its own: the shared window closed or the shared display went away.
    public enum Reason: Sendable, Equatable {
        case none
        case windowClosed
        case displayGone
    }

    public let kind: DesktopSurfaceKind
    public let id: Int
    public let name: String
    public let reason: Reason

    public init(kind: DesktopSurfaceKind, id: Int, name: String, reason: Reason) {
        self.kind = kind
        self.id = id
        self.name = name
        self.reason = reason
    }
}

/// The Mac's displays and windows for the Show menu (the protocol's `surfaces` reply). Names are cleaned.
public struct DesktopSurfaceList: Sendable, Equatable {
    public struct Entry: Sendable, Equatable, Identifiable {
        public let id: Int
        public let name: String

        public init(id: Int, name: String) {
            self.id = id
            self.name = name
        }
    }

    public let displays: [Entry]
    public let windows: [Entry]

    public init(displays: [Entry], windows: [Entry]) {
        self.displays = displays
        self.windows = windows
    }
}

/// Where a guest connection stands at the share server's Admit prompt (the page's admission event).
public enum GuestAdmission: String, Sendable {
    case waiting
    case admitted
}

/// Who holds the 2 s input lease, from a guest viewer's side (desktopClient.ts LeaseState).
public enum GuestLeaseState: String, Sendable {
    case you, other, owner, physical, unavailable, free
}

/// A guest's lease message. `name` is set only for `other` (cleaned upstream and again here); never logged.
public struct GuestLease: Sendable, Hashable {
    public let state: GuestLeaseState
    public let name: String

    public init(state: GuestLeaseState, name: String) {
        self.state = state
        self.name = name
    }
}

public enum DesktopClipOp: String, Sendable, Equatable {
    case copy
    case paste
}

/// How a clipboard transfer ended, as the page names it. A name this build does not know is `failed`.
public enum DesktopClipOutcome: String, Sendable, Equatable {
    case copied
    case sent
    case empty
    /// The Mac's clipboard holds a concealed item (a password manager's).
    case hidden
    /// macOS is asking at the Mac before Portty reads its clipboard.
    case approval
    case tooLarge
    case failed
}

/// A page event (`ViewerInbound.event(name:json:)`), typed. Only these cases drive native state (T-03-08).
public enum ViewerEvent: Sendable, Equatable {
    case status(DesktopPageStatus)
    /// The page decoded a frame of the current stream (true), or lost it (false).
    case picture(Bool)
    /// The page's `play()` was refused; native answers with the play command.
    case needsPlay
    /// Laptop layout: a pointer-style tap on the stage, which only zooms and pans (the page sends it at most once per 10 s).
    case stageTap
    /// The Mac's state message. `locked` is the Mac viewer's reading: the message's locked flag, or the locked state.
    case state(DesktopMacState, locked: Bool)
    /// The Mac's unlock progress (own-account viewers only), or the page's own error when it could not send.
    case unlock(UnlockStatus)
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
    case surface(DesktopSurface)
    case surfaces(DesktopSurfaceList)
    /// The list did not come (the client's 5 s timeout, a refusal, or no connection).
    case surfacesFailed
    /// The Mac refused or failed this viewer's pick.
    case selectFailed
    /// The page dropped input; `reason` is "viewOnly" or "locked" (each at most once per 10 s).
    case inputBlocked(reason: String)
    /// A clipboard transfer ended. `text` is the Mac's clipboard text, only for a copy that ended `copied`.
    case clip(op: DesktopClipOp, outcome: DesktopClipOutcome, text: String?)
    /// The stage's local zoom changed: `scale` 1 to 5 (clamped here), `fit` when a fit set it.
    case zoom(scale: Double, fit: Bool)
    case probe(ViewerProbe)
    /// A guest connection's admission: waiting at the Mac's Admit prompt, then admitted.
    case admission(GuestAdmission)
    /// Guest only: who holds the input lease.
    case lease(GuestLease)
    /// Guest only: the page's client ended for good (its `guest_final` status) with this reason.
    case guestFinal(reason: String)
    /// DEBUG dry input only: a name-free summary of one frame the page kept back (`move`, `btn:0:d`, `key:KeyA:u`...).
    case inputProbe(String)
    /// An event name this build does not handle. Ignored; its payload is never kept or logged.
    case unknown(String)

    /// Errors never carry the payload.
    public static func decode(name: String, json: String) throws(ViewerBridgeError) -> ViewerEvent {
        let data = Data(json.utf8)
        guard let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw .malformed }
        switch name {
        case "status":
            guard let kind = fields["s"] as? String else { throw .malformed }
            if kind == "guest_final" { return .guestFinal(reason: fields["reason"] as? String ?? "") }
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
                surface: try bool(fields["surface"]), unlock: try bool(fields["unlock"]), audio: try bool(fields["audio"]),
                shortcuts: shortcuts(fields["shortcuts"])))
        case "surface":
            guard let kind = (fields["kind"] as? String).flatMap(DesktopSurfaceKind.init),
                  let id = ViewerInbound.integer(fields["id"]), let name = fields["name"] as? String
            else { throw .malformed }
            let reason: DesktopSurface.Reason = switch fields["reason"] as? String {
            case "window_closed": .windowClosed
            case "display_gone": .displayGone
            default: .none
            }
            return .surface(DesktopSurface(kind: kind, id: id, name: DesktopBarAvailability.cleanName(name), reason: reason))
        case "surfaces":
            return .surfaces(DesktopSurfaceList(displays: try entries(fields["displays"]), windows: try entries(fields["windows"])))
        case "surfacesFailed":
            return .surfacesFailed
        case "selectFailed":
            return .selectFailed
        case "inputBlocked":
            guard let reason = fields["reason"] as? String else { throw .malformed }
            return .inputBlocked(reason: reason)
        case "clip":
            guard let op = (fields["op"] as? String).flatMap(DesktopClipOp.init), let name = fields["outcome"] as? String
            else { throw .malformed }
            var outcome = DesktopClipOutcome(rawValue: name) ?? .failed
            let text = op == .copy && outcome == .copied ? fields["text"] as? String : nil
            // A copy that says copied without its text did not copy anything.
            if op == .copy, outcome == .copied, text == nil { outcome = .failed }
            return .clip(op: op, outcome: outcome, text: text)
        case "zoom":
            guard let n = fields["scale"] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite
            else { throw .malformed }
            return .zoom(scale: min(5, max(1, n.doubleValue)), fit: try bool(fields["fit"]))
        case "admission":
            // A state this build does not know is ignored like an unknown event, never thrown with its payload.
            guard let state = (fields["state"] as? String).flatMap(GuestAdmission.init) else { return .unknown(name) }
            return .admission(state)
        case "lease":
            // A state this build does not know is ignored, never thrown with its payload.
            guard let state = (fields["state"] as? String).flatMap(GuestLeaseState.init) else { return .unknown(name) }
            let holder = state == .other ? fields["name"] as? String ?? "" : ""
            return .lease(GuestLease(state: state, name: DesktopBarAvailability.cleanName(holder)))
        case "needsPlay":
            return .needsPlay
        case "stageTap":
            return .stageTap
        case "state":
            guard let kind = fields["s"] as? String else { throw .malformed }
            let state = DesktopMacState(kind: kind)
            // A page from before the flag sends none; the locked state alone still counts.
            let flag = fields["locked"] == nil ? false : try bool(fields["locked"])
            return .state(state, locked: flag || state == .locked)
        case "unlock":
            guard let state = (fields["state"] as? String).flatMap(UnlockStatus.State.init) else { throw .malformed }
            return .unlock(UnlockStatus(
                state: state, failures: ViewerInbound.integer(fields["failures"]) ?? 0,
                waitMs: ViewerInbound.integer(fields["waitMs"]) ?? 0,
                reason: (fields["reason"] as? String).flatMap(UnlockStatus.Reason.init) ?? .none,
                byPortty: fields["byPortty"] == nil ? false : try bool(fields["byPortty"])))
        case "inputProbe":
            // At most 64 characters of letters, digits and `:._-`; anything else is dropped.
            guard let summary = fields["s"] as? String, (1...64).contains(summary.count),
                  summary.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ":._-".contains($0)) })
            else { throw .malformed }
            return .inputProbe(summary)
        case "probe":
            guard let probe = try? JSONDecoder().decode(ViewerProbe.self, from: data) else { throw .malformed }
            return .probe(probe)
        default:
            return .unknown(name)
        }
    }

    private static func entries(_ value: Any?) throws(ViewerBridgeError) -> [DesktopSurfaceList.Entry] {
        guard let items = value as? [[String: Any]] else { throw .malformed }
        var out: [DesktopSurfaceList.Entry] = []
        for item in items {
            guard let id = ViewerInbound.integer(item["id"]), let name = item["name"] as? String else { throw .malformed }
            out.append(.init(id: id, name: DesktopBarAvailability.cleanName(name)))
        }
        return out
    }

    /// The optional map is read softly (T-04-31): a bad entry is skipped, never failing the rights (which gate Control).
    private static func shortcuts(_ value: Any?) -> [String: HostShortcut]? {
        guard let map = value as? [String: Any] else { return nil }
        let code = { (s: String) in (1...32).contains(s.count) && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }
        var out: [String: HostShortcut] = [:]
        for (name, entry) in map where out.count < 64 {
            guard let entry = entry as? [String: Any], let keys = entry["keys"] as? [String], keys.count <= 6,
                  keys.allSatisfy(code), let enabled = try? bool(entry["enabled"])
            else { continue }
            out[name] = HostShortcut(keys: keys, enabled: enabled)
        }
        return out
    }

    /// JSONSerialization turns 0 and 1 into NSNumbers too: only a JSON boolean passes.
    private static func bool(_ value: Any?) throws(ViewerBridgeError) -> Bool {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { throw .malformed }
        return n.boolValue
    }
}
