import Foundation

/// One beat of a scripted guest Mac. Every server text and close is a line of mac-v2.0.1/signal-guest-v1.jsonl, named by
/// `fixture` (ScriptedGuestTests checks each one against the fixture).
public enum GuestStep: Sendable, Equatable {
    case server(fixture: String, text: String)
    case pause(milliseconds: Int)
    case close(fixture: String, code: Int, reason: String)
    /// A close the fixture has no line for: a dropped socket (1006), or 4410, which the guest page reads as share ended
    /// (desktopClient.ts GUEST_CLOSE; manager.go CloseDesktopOff).
    case drop(code: Int, reason: String)
}

/// What a scripted guest Mac does after the viewer's hello.
public enum GuestScenario: String, Sendable, CaseIterable {
    /// The share server's opening, then the Admit prompt that nobody answers.
    case waiting
    /// The upgrade succeeds, then the share server closes with 4401: the link is gone.
    case tokenInvalidClose
    /// Waiting at Admit, then the Mac's owner taps Deny.
    case deny
    /// Waiting at Admit until the Mac gives up (5 minutes there, a pause here).
    case admitTimeout
    /// Admitted with control and clipboard, then the sharer removes this guest.
    case revoke
    /// Admitted, then the sharer stops sharing (4433).
    case shareEnded
    /// Admitted, then the share ends with 4410.
    case shareEnded4410
    /// Admitted, then a newer connection from this device takes over.
    case replaced
    /// The share server has no room for another viewer.
    case full
    /// Waiting at Admit when the socket drops.
    case waitingThenDrop
    /// Waiting, admitted view-only, then the host grants control and clipboard (the connection stays).
    case admitGrant
    /// Admitted view-only and left so (the connection stays).
    case admittedViewOnly
    /// Admitted with control and clipboard, then the socket drops (a network blip).
    case blip
    /// The redial after a blip: the Mac re-admits this device at once with its stored grants, no waiting card
    /// (guest_viewer.go:133-141).
    case readmit

    public var steps: [GuestStep] {
        switch self {
        case .waiting: [Self.helloGuest, Self.admissionWaiting]
        case .tokenInvalidClose: [Self.helloGuest, .close(fixture: "close-token-invalid", code: 4401, reason: "token_invalid")]
        case .deny: [Self.helloGuest, Self.admissionWaiting, Self.beat, .close(fixture: "close-denied", code: 4430, reason: "denied")]
        case .admitTimeout:
            [Self.helloGuest, Self.admissionWaiting, Self.beat, .close(fixture: "close-admit-timeout", code: 4431, reason: "admit_timeout")]
        case .revoke:
            [Self.helloGuest, Self.admitted, Self.rightsControlAndClipboard, Self.beat,
             .close(fixture: "close-revoked", code: 4432, reason: "revoked")]
        case .shareEnded: [Self.helloGuest, Self.admitted, Self.beat, .close(fixture: "close-share-ended", code: 4433, reason: "share_ended")]
        case .shareEnded4410: [Self.helloGuest, Self.admitted, Self.beat, .drop(code: 4410, reason: "share_ended")]
        case .replaced: [Self.helloGuest, Self.admitted, Self.beat, .close(fixture: "close-replaced", code: 4434, reason: "replaced")]
        // guest_viewer.go:79 refuses before its hello.
        case .full: [.close(fixture: "close-full", code: 4429, reason: "full")]
        case .waitingThenDrop: [Self.helloGuest, Self.admissionWaiting, Self.beat, .drop(code: 1006, reason: "")]
        case .admitGrant:
            [Self.helloGuest, Self.admissionWaiting, Self.beat, Self.admitted, Self.rightsViewOnly, Self.beat,
             Self.rightsControlAndClipboard]
        case .admittedViewOnly: [Self.helloGuest, Self.admitted, Self.rightsViewOnly]
        case .blip: [Self.helloGuest, Self.admitted, Self.rightsControlAndClipboard, Self.beat, .drop(code: 1006, reason: "")]
        case .readmit: [Self.helloGuest, Self.admitted, Self.rightsControlAndClipboard]
        }
    }

    static let beat = GuestStep.pause(milliseconds: 300)

    static let helloGuest = GuestStep.server(
        fixture: "hello-guest",
        text: #"{"type":"hello","v":1,"viewer":"0123456789abcdef","caps":{"input":1,"video":1},"rights":{"clipboard":false,"control":false,"surface":false}}"#)
    static let admissionWaiting = GuestStep.server(fixture: "admission-waiting", text: #"{"type":"admission","state":"waiting"}"#)
    static let admitted = GuestStep.server(fixture: "admission-admitted", text: #"{"type":"admission","state":"admitted"}"#)
    static let rightsViewOnly = GuestStep.server(
        fixture: "rights-view-only", text: #"{"type":"rights","rights":{"clipboard":false,"control":false,"surface":false}}"#)
    static let rightsControlAndClipboard = GuestStep.server(
        fixture: "rights-control-and-clipboard",
        text: #"{"type":"rights","rights":{"clipboard":true,"control":true,"surface":false}}"#)
}

/// A fake share server: waits for the viewer's hello, then plays its steps. It answers pings and ignores every other
/// client message (offers, answers, input), so unscripted input never fails the stream.
actor ScriptedGuestConnection: WireConnection {
    nonisolated let events: AsyncThrowingStream<WireEvent, Error>
    private let continuation: AsyncThrowingStream<WireEvent, Error>.Continuation
    private let steps: [GuestStep]
    private let clock: any Clock<Duration>
    private let hellos: Counter
    private var closed = false
    private var player: Task<Void, Never>?

    init(steps: [GuestStep], clock: any Clock<Duration>, hellos: Counter) {
        let (stream, continuation) = AsyncThrowingStream<WireEvent, Error>.makeStream()
        self.events = stream
        self.continuation = continuation
        self.steps = steps
        self.clock = clock
        self.hellos = hellos
        continuation.onTermination = { [weak self] _ in
            Task { await self?.close() }
        }
    }

    func send(_ message: WireMessage) throws {
        guard !closed else { throw MacBackendError.unreachable(.connectionLost) }
        guard case .text(let text) = message,
              let fields = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        else { return }
        switch fields["type"] as? String {
        case "hello" where player == nil:
            _ = hellos.next()
            player = Task { await play() }
        case "ping":
            guard let n = ViewerInbound.integer(fields["n"]) else { return }
            continuation.yield(.message(.text(#"{"type":"pong","n":\#(n)}"#)))
        default:
            return
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        player?.cancel()
        continuation.yield(.closed(code: 1000, reason: ""))
        continuation.finish()
    }

    private func play() async {
        for step in steps {
            guard !closed else { return }
            switch step {
            case .server(_, let text):
                continuation.yield(.message(.text(text)))
            case .pause(let milliseconds):
                do { try await clock.sleep(for: .milliseconds(milliseconds)) } catch { return }
            case .close(_, let code, let reason), .drop(let code, let reason):
                closed = true
                continuation.yield(.closed(code: code, reason: reason))
                continuation.finish()
                return
            }
        }
    }
}
