import Foundation
import Observation
import OSLog
import PorttyKit
import SwiftUI

/// A toast over the stage (UI-SPEC Toasts). `id` restarts the timer when the same text shows again.
struct DesktopToast: Equatable {
    let id: Int
    let text: String
    let seconds: Double
}

/// One desktop connection: the bundled page runs the viewer and the reconnect machine, and this model carries its
/// signalling over native code (DesktopSignalRelay mints the capability and opens /desktop/ws with the Origin). No
/// message this model sends to the page carries a capability or a URL (CONTEXT D-06).
@MainActor @Observable
final class DesktopSessionModel {
    enum Status: Equatable {
        case connecting
        /// The page's client is streaming (its picture may still be decoding: see hasPicture).
        case live
        case reconnecting
        /// 30 s without a picture (the page's own clock); the page keeps retrying.
        case unreachable
        /// A fixed outcome: the page is suspended and nothing retries until Try Again.
        case final(DesktopFinalState)

        var isReconnecting: Bool { self == .reconnecting || self == .unreachable }
    }

    private(set) var status = Status.connecting
    /// The page decoded a frame of the current stream (its `picture` event).
    private(set) var hasPicture = false
    private(set) var probe: ViewerProbe?
    /// The Mac's last state message on this connection (stage cards).
    private(set) var macState: DesktopMacState?
    /// When the current reconnecting episode began; the screen shows "Still trying." 20 s after it.
    private(set) var reconnectingSince: ContinuousClock.Instant?
    /// Set by the screen 20 s after reconnectingSince; cleared when the episode ends.
    var stillTrying = false
    /// Set on recovery from reconnecting; the screen clears it after 1.5 s.
    var backOnline = false
    /// The Mac reports this viewer is below its quality floor, and the user has not dismissed the banner (D-24).
    private(set) var slowConnection = false
    /// Someone at the Mac holds the input lease (physical input).
    private(set) var heldAtMac = false
    /// The page's watcher says the media path looks blocked (ICE stuck after the answer, D-25).
    private(set) var localNetworkBlocked = false
    /// The latest signalling open reached the Mac, so a missing picture is a media-path problem, not an unreachable Mac.
    private(set) var macAnswered = false

    /// Unmute played on this connection. Never stored: every connection starts muted (CONTEXT D-18).
    private(set) var soundOn = false
    /// The latest hello's rights and caps; nil until the first hello.
    private(set) var rights: DesktopRights?
    private(set) var toast: DesktopToast?

    /// Signalling works but no picture gets through: the combined No picture card (RESEARCH Pattern 7).
    var noPicture: Bool { !hasPicture && (localNetworkBlocked || (status == .unreachable && macAnswered)) }

    let host: MacHost

    /// Delivers one bridge message to the page; ViewerWebHost sets it.
    @ObservationIgnored var post: (String) -> Void = { _ in }
    /// Every decoded page message, before it is handled (tests).
    @ObservationIgnored var onPageMessage: ((ViewerInbound) -> Void)?

    @ObservationIgnored private let relay: DesktopSignalRelay
    @ObservationIgnored private let signals = AsyncStream<ViewerInbound>.makeStream()
    @ObservationIgnored private var generation: Int?
    /// The page was suspended for the background; the next active phase resumes it.
    @ObservationIgnored private var suspended = false
    /// Dismissed during this slow episode: stays hidden until the Mac reports a recovery.
    @ObservationIgnored private var slowDismissed = false
    @ObservationIgnored private var openedGeneration: Int?
    @ObservationIgnored private var toastCount = 0
    /// The sound hint shows once per screen visit (one model per visit).
    @ObservationIgnored private var soundHintShown = false

    static let soundHint = "Sound is off. Tap Unmute to hear this Mac."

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
            Self.log.error("bridge message rejected: \(String(describing: error), privacy: .public)") // sec02-allow: ViewerBridgeError is a bare case that never carries the message
            return nil
        }
        onPageMessage?(message)
        switch message {
        case .ready:
            post(ViewerOutbound.command(name: "init", json: Self.debugProbe ? #"{"debug":true}"# : #"{"debug":false}"#).encode())
            // A page reloaded in the background or behind a final state (content process crash) must not stream.
            if suspended || isFinal { post(ViewerOutbound.command(name: "suspend", json: "{}").encode()) }
        case .signalOpen(let n):
            generation = n
            signals.continuation.yield(message)
        case .signalSend, .signalClose:
            signals.continuation.yield(message)
        case .check:
            // Answered from the last open failure, never from the Mac's /desktop/check (D-05 reconciled).
            guard let failure = await relay.lastOpenFailure else { return DesktopCheckVerdict.retry.rawValue }
            if let final = DesktopOpenVerdict.final(for: failure) { enterFinal(final) }
            return DesktopOpenVerdict.check(for: failure).rawValue
        case .beforeRedial:
            // A final state never redials on its own (CONTEXT D-06, D-07).
            return isFinal ? "stop" : "go"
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
        post(event.encode())
        switch event {
        case .signalOpened(let n):
            openedGeneration = n
            macAnswered = true
        case .signalClosed(let n, _) where n > (openedGeneration ?? 0):
            // A newer generation closed without opening: the open itself failed. Older generations' closes say nothing.
            macAnswered = false
        default:
            break
        }
        // The page ends its own loop on 4401 and 4410 but retries 4429; a final close stops it either way.
        if case .signalClosed(_, let code) = event,
           let final = DesktopOpenVerdict.final(forClose: DesktopClose(code: code, reason: "")) {
            enterFinal(final)
        }
    }

    private func apply(event name: String, json: String) {
        do {
            apply(try ViewerEvent.decode(name: name, json: json))
        } catch {
            Self.log.error("page event rejected: \(String(describing: error), privacy: .public)") // sec02-allow: ViewerBridgeError is a bare case that never carries the event
        }
    }

    /// The page's events drive the screen's state. Native never redials: the page owns reconnect (CONTEXT D-07).
    func apply(_ event: ViewerEvent) {
        switch event {
        case .status(let page):
            // Only Try Again leaves a final state; a late status from the stopped client changes nothing.
            guard !isFinal else { return }
            switch page {
            case .connecting: setStatus(.connecting)
            case .streaming:
                if status.isReconnecting { backOnline = true }
                setStatus(.live)
            case .reconnecting: setStatus(.reconnecting)
            case .unreachable: setStatus(.unreachable)
            case .tokenRejected: enterFinal(.refused)
            case .desktopOff: enterFinal(.desktopOff)
            case .otherAccount: enterFinal(.otherAccount)
            case .unknown: break
            }
        case .picture(let on):
            hasPicture = on
            // A picture proves the path; the watcher of the connection that blocked never clears on its own.
            if on { localNetworkBlocked = false }
            if on, !soundHintShown, !soundOn, rights?.audio == true {
                soundHintShown = true
                showToast(Self.soundHint, seconds: 3)
            }
        case .sound(let on, let refused, let unavailable):
            soundOn = on && status == .live
            if soundOn, toast?.text == Self.soundHint { toast = nil }
            if refused {
                showToast("Couldn't turn sound on. Tap Unmute to try again.")
            } else if unavailable {
                showToast("Sound isn't available from this Mac right now.")
            }
        case .rights(let rights):
            self.rights = rights
        case .quality(let slow):
            if slow {
                slowConnection = !slowDismissed
            } else {
                slowConnection = false
                slowDismissed = false
            }
        case .localNetwork(let blocked):
            localNetworkBlocked = blocked
        case .control(let held):
            heldAtMac = held
        case .state(let state):
            macState = state
        case .needsPlay:
            // The page's play() was refused; WebKit runs native's call into the page as a user gesture, so play now starts.
            post(ViewerOutbound.command(name: "play", json: "{}").encode())
        case .probe(let probe):
            self.probe = probe
        case .unknown:
            break
        }
    }

    /// The Sound button: the page answers with a sound event (CONTEXT D-12).
    func toggleSound() {
        post(ViewerOutbound.command(name: soundOn ? "mute" : "unmute", json: "{}").encode())
    }

    func showToast(_ text: String, seconds: Double = 1.5) {
        toastCount += 1
        toast = DesktopToast(id: toastCount, text: text, seconds: seconds)
    }

    func clearToast(_ id: Int) {
        if toast?.id == id { toast = nil }
    }

    /// Hides the Slow connection banner until the next slow episode after a recovery (D-24).
    func dismissSlow() {
        slowConnection = false
        slowDismissed = true
    }

    /// Try Again on a final state: one new connection attempt from a fresh page client (UI-SPEC Final states).
    /// On the Can't reach and No picture cards: an immediate redial; the page keeps retrying regardless.
    func tryAgain() {
        guard isFinal else { return wake(.foreground) }
        macState = nil
        resetNotices()
        setStatus(.connecting)
        post(ViewerOutbound.command(name: "resume", json: "{}").encode())
    }

    /// The page stops for good: suspend drops its client, so nothing redials and Try Again's resume builds a new one.
    private func enterFinal(_ final: DesktopFinalState) {
        guard !isFinal else { return }
        hasPicture = false
        backOnline = false
        resetNotices()
        setStatus(.final(final))
        post(ViewerOutbound.command(name: "suspend", json: "{}").encode())
    }

    /// Foreground or a network change: the page's client probes or redials at once.
    func wake(_ signal: WakeSignal) {
        guard !suspended else { return }
        post(ViewerOutbound.command(name: "wake", json: #"{"reason":"external"}"#).encode())
    }

    /// Background suspends the page (its peer connection closes, so the Mac stops encoding); the next active phase
    /// resumes it with a fresh client. Inactive changes nothing (RESEARCH Pitfall 11).
    func scene(_ phase: ScenePhase) {
        switch phase {
        case .background:
            // A final state stays put: a resume would start the retries it ended.
            guard !suspended, !isFinal else { return }
            suspended = true
            post(ViewerOutbound.command(name: "suspend", json: "{}").encode())
            hasPicture = false
            backOnline = false
            macState = nil
            resetNotices()
            setStatus(.connecting)
        case .active:
            if suspended {
                suspended = false
                post(ViewerOutbound.command(name: "resume", json: "{}").encode())
            } else {
                wake(.foreground)
            }
        default:
            break
        }
    }

    /// The web content process died; ViewerWebHost reloads the page, which starts its own handshake (Pitfall 14).
    func contentProcessTerminated() {
        hasPicture = false
        backOnline = false
        resetNotices()
        if !isFinal { setStatus(.reconnecting) }
    }

    /// A fresh page client starts with no notices.
    private func resetNotices() {
        slowConnection = false
        slowDismissed = false
        heldAtMac = false
        localNetworkBlocked = false
        macAnswered = false
        openedGeneration = nil
    }

    private var isFinal: Bool {
        if case .final = status { return true }
        return false
    }

    private func setStatus(_ new: Status) {
        // The page mutes on every new connection; the glyph follows at once.
        if new != .live { soundOn = false }
        if new.isReconnecting, !status.isReconnecting { reconnectingSince = .now }
        if !new.isReconnecting {
            reconnectingSince = nil
            stillTrying = false
        }
        status = new
    }
}
