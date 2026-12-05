import Foundation

/// One beat of a scripted guest Mac. Every server text and close is a line of mac-v2.0.1/signal-guest-v1.jsonl, named by
/// `fixture` (ScriptedGuestTests checks each one against the fixture).
public enum GuestStep: Sendable, Equatable {
    case server(fixture: String, text: String)
    case pause(milliseconds: Int)
    case close(fixture: String, code: Int, reason: String)
}

/// What a scripted guest Mac does after the viewer's hello.
public enum GuestScenario: String, Sendable, CaseIterable {
    /// The share server's opening, then the Admit prompt that nobody answers.
    case waiting
    /// The upgrade succeeds, then the share server closes with 4401: the link is gone.
    case tokenInvalidClose
    /// Waiting at Admit, then the Mac's owner taps Deny.
    case deny

    public var steps: [GuestStep] {
        switch self {
        case .waiting: [Self.helloGuest, Self.admissionWaiting]
        case .tokenInvalidClose: [Self.helloGuest, .close(fixture: "close-token-invalid", code: 4401, reason: "token_invalid")]
        case .deny: [Self.helloGuest, Self.admissionWaiting, .pause(milliseconds: 300), .close(fixture: "close-denied", code: 4430, reason: "denied")]
        }
    }

    static let helloGuest = GuestStep.server(
        fixture: "hello-guest",
        text: #"{"type":"hello","v":1,"viewer":"0123456789abcdef","caps":{"input":1,"video":1},"rights":{"clipboard":false,"control":false,"surface":false}}"#)
    static let admissionWaiting = GuestStep.server(fixture: "admission-waiting", text: #"{"type":"admission","state":"waiting"}"#)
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
            case .close(_, let code, let reason):
                closed = true
                continuation.yield(.closed(code: code, reason: reason))
                continuation.finish()
                return
            }
        }
    }
}
