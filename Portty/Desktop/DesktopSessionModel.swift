import Foundation
import Observation
import OSLog
import PorttyKit

/// One desktop connection: the bundled page runs the viewer and the reconnect machine, and this model carries its
/// signalling over native code (DesktopSignalRelay mints the capability and opens /desktop/ws with the Origin). No
/// message this model sends to the page carries a capability or a URL (CONTEXT D-06).
@MainActor @Observable
final class DesktopSessionModel {
    enum Status: Equatable {
        case connecting
        /// The Mac's signalling answered the page (its first frame reached the page).
        case live
    }

    /// The page's debug probe (DEBUG builds only): what the web view's WebRTC sees.
    struct Probe: Decodable, Equatable {
        let secure: Bool
        let rtc: Bool
        let h264: Bool
        let frames: Int
    }

    private(set) var status = Status.connecting
    /// The page decoded a frame of the current stream (its `picture` event).
    private(set) var hasPicture = false
    private(set) var probe: Probe?

    let host: MacHost

    /// Delivers one bridge message to the page; ViewerWebHost sets it.
    @ObservationIgnored var post: (String) -> Void = { _ in }
    /// Every decoded page message, before it is handled (tests).
    @ObservationIgnored var onPageMessage: ((ViewerInbound) -> Void)?

    @ObservationIgnored private let relay: DesktopSignalRelay
    @ObservationIgnored private let signals = AsyncStream<ViewerInbound>.makeStream()
    @ObservationIgnored private var generation: Int?

    private static let log = Logger(subsystem: "app.portty.mobile", category: "desktop")

    #if DEBUG
    private static let debugProbe = true
    #else
    private static let debugProbe = false
    #endif

    init(host: MacHost, backend: any MacBackend) {
        self.host = host
        let relay = DesktopSignalRelay(backend: backend)
        self.relay = relay
        // Both loops live as long as the model. The Mac's frames go to the page in the relay's order.
        let events = relay.events
        Task { [weak self] in
            for await event in events { self?.forward(event) }
        }
        // One consumer keeps the page's opens, frames and closes in order.
        let items = signals.stream
        Task {
            for await item in items {
                switch item {
                case .signalOpen(let n): await relay.open(n: n)
                case .signalSend(let n, let frame): await relay.send(n: n, frame: frame)
                case .signalClose(let n, let code): await relay.close(n: n, code: code)
                default: continue
                }
            }
        }
    }

    deinit { signals.continuation.finish() }

    /// One message from the page; the return value is the bridge reply.
    func handle(_ text: String) async -> String? {
        let message: ViewerInbound
        do {
            message = try ViewerInbound.decode(text)
        } catch {
            // The error is a bare case: it never carries the message.
            Self.log.error("bridge message rejected: \(String(describing: error), privacy: .public)")
            return nil
        }
        onPageMessage?(message)
        switch message {
        case .ready:
            post(ViewerOutbound.command(name: "init", json: Self.debugProbe ? #"{"debug":true}"# : #"{"debug":false}"#).encode())
        case .signalOpen(let n):
            generation = n
            signals.continuation.yield(message)
        case .signalSend, .signalClose:
            signals.continuation.yield(message)
        case .check:
            // shortcut: always retry; plan 03-08 maps the relay's lastOpenFailure to a verdict.
            return "retry"
        case .beforeRedial:
            return "go"
        case .event(let name, let json):
            apply(event: name, json: json)
        }
        return nil
    }

    /// Closes the Mac's signalling for the current generation.
    func stop() async {
        guard let generation else { return }
        self.generation = nil
        await relay.close(n: generation, code: 1000)
    }

    private func forward(_ event: ViewerOutbound) {
        if case .signalFrame = event { status = .live }
        post(event.encode())
    }

    private func apply(event name: String, json: String) {
        switch name {
        case "picture":
            let fields = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
            hasPicture = fields?["on"] as? Bool == true
        case "needsPlay":
            // The page's play() was refused; WebKit runs native's call into the page as a user gesture, so play now starts.
            post(ViewerOutbound.command(name: "play", json: "{}").encode())
        case "probe":
            probe = try? JSONDecoder().decode(Probe.self, from: Data(json.utf8))
        default:
            break // status and later chrome events are mapped by plan 03-08
        }
    }
}
