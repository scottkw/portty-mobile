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

/// The zoom HUD's text; each zoom event gets a new `id`, so its 1 s timer restarts (UI-SPEC Toasts, Zoom HUD).
struct DesktopZoomHUD: Equatable {
    let id: Int
    let text: String
}

/// Whether the Send Keys items can be used now, and the window share caption when they cannot for that reason.
struct SendKeysAvailability: Equatable {
    let enabled: Bool
    let caption: String?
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

    /// The Show menu's list: asked for each time the menu opens.
    enum SurfaceList: Equatable {
        case loading
        case failed
        case ready(DesktopSurfaceList)
    }

    /// A pick in flight; the current picture stays until the Mac confirms it.
    struct SurfacePick: Equatable {
        let serial: Int
        let kind: DesktopSurfaceKind
        let id: Int
        let name: String
        let previous: String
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
    /// Spoken by the screen on a real lock or unlock of the Mac, never on a local reset (Try Again, background).
    private(set) var lockAnnouncement: DesktopToast?
    /// What the Mac shows, as it last said.
    private(set) var surface: DesktopSurface?
    private(set) var surfaceList = SurfaceList.loading
    private(set) var switching: SurfacePick?
    /// The user's View Only or Control choice for this visit to the screen (one model per visit); nil is the default.
    /// Never stored (CONTEXT D-20).
    private(set) var chosenMode: DesktopControlMode?
    /// The clipboard transfer in flight; both Clipboard buttons are disabled meanwhile (one at a time).
    private(set) var clipTransfer: DesktopClipOp?
    /// The page's local zoom (1 to 5), for Fit to Screen's subtitle.
    private(set) var zoomScale = 1.0
    /// Shown while the zoom changes; the screen hides it zoomHUDSeconds after the last zoom event.
    private(set) var zoomHUD: DesktopZoomHUD?
    /// Desktop Options > Touch, remembered per device by touchStore (the only stored desktop setting).
    private(set) var touchMode: DesktopTouchMode
    /// The soft keyboard is up: the hidden responder (DesktopKeyInput) is first responder, and it keeps this current.
    var keyboardUp = false
    /// Key capture (IPAD-05, CONTEXT D-15): every hardware key, Cmd included, goes to the Mac until the release chord.
    /// Off by default, per desktop, never stored.
    private(set) var captureKeyboard = false
    /// Capture ended because the window lost key focus or went to the background; windowBecameKey() shows the notice
    /// once and clears it.
    var releasedWhileUnfocused = false
    /// The Lock This Mac alert is showing (Lock Screen... picked from a Send Keys menu).
    var confirmingLock = false
    /// The Mac reports it is locked (the state's locked flag, or the locked state), on this connection.
    private(set) var isLocked = false
    /// The Unlock This Mac sheet is up: once per lock episode on its own, then from the lock card's button.
    var showingUnlock = false
    /// The Mac's last unlock message in this lock episode, and when it came (waits count down from then). Never
    /// `unlocked`: who unlocked only picks the toast. Holds no password: the protocol carries none back.
    private(set) var unlockStatus: UnlockStatus?
    private(set) var unlockStatusAt: ContinuousClock.Instant?
    /// When the sheet last sent, with no answer since; the no-answer line shows 8 s after it.
    private(set) var unlockSentAt: ContinuousClock.Instant?

    /// The hello granted unlock. Never for a guest, whatever a rights message says: no password goes to someone
    /// else's Mac (T-05-25), so neither the unlock sheet nor its privacy cover can show.
    var canUnlock: Bool { rights?.unlock == true && !isGuest }

    /// Control when the hello grants it and the user has not chosen View Only; otherwise View Only.
    var mode: DesktopControlMode { rights?.control == true ? (chosenMode ?? .control) : .view }

    /// Signalling works but no picture gets through: the combined No picture card (RESEARCH Pattern 7).
    var noPicture: Bool { !hasPicture && (localNetworkBlocked || (status == .unreachable && macAnswered)) }

    let host: MacHost
    /// Own account (minted capability) or someone else's Share Desktop link. Never logged: a guest link holds its token.
    let desktopMode: DesktopMode
    /// The guest connection's place at the Mac's Admit prompt; nil for own-account desktops and before the first word.
    private(set) var guestAdmission: GuestAdmission?
    /// How the guest connection ended for good (GuestSessionPolicy); nil while it lives. Plan 05-09 shows and speaks it.
    private(set) var guestEnded: GuestEnd?
    /// Who holds the input lease, as the guest's Mac last said. Memory only, never logged (T-05-14).
    private(set) var guestLease: GuestLease?
    /// The lease banner's holder: only while the guest has control, since without it nothing of theirs waits (U-18).
    var leaseShown: GuestLease? { rights?.control == true ? guestLease : nil }

    /// Delivers one bridge message to the page; ViewerWebHost sets it.
    @ObservationIgnored var post: (String) -> Void = { _ in }
    /// Shows or hides the soft keyboard; ViewerWebHost sets it. Only the Keyboard toggle and the Hide key call it.
    @ObservationIgnored var setKeyboard: (Bool) -> Void = { _ in }
    /// The hardware key handler shared by the capture view and the soft-keyboard responder (one set of held keys).
    @ObservationIgnored let hardwareKeys = DesktopHardwareKeys()
    /// Makes the capture view first responder when nothing else in the window holds the keyboard; its host sets it.
    @ObservationIgnored var claimKeys: () -> Void = {}
    /// Every decoded page message, before it is handled (tests).
    @ObservationIgnored var onPageMessage: ((ViewerInbound) -> Void)?

    @ObservationIgnored private let relay: DesktopSignalRelay
    @ObservationIgnored private let backend: any MacBackend
    /// Every guest relay event, open failure, check, redial question and scene change goes through this (05-04).
    @ObservationIgnored private var guestPolicy = GuestSessionPolicy()
    /// Whether this device has a tailnet address: relabels a guest's first failed connect as Tailscale off. Tests set it.
    @ObservationIgnored var tailscaleUp: () -> Bool = TailscaleInterface.isUp
    @ObservationIgnored private let signals = AsyncStream<ViewerInbound>.makeStream()
    @ObservationIgnored private var generation: Int?
    /// The page was suspended for the background; the next active phase resumes it.
    @ObservationIgnored private var suspended = false
    /// The screen went away (stop); no open reaches the Mac until restart.
    @ObservationIgnored private var stopped = false
    /// The first 4401 for this page client was already turned into a redial (D-06).
    @ObservationIgnored private var tokenRetryUsed = false
    /// Dismissed during this slow episode: stays hidden until the Mac reports a recovery.
    @ObservationIgnored private var slowDismissed = false
    @ObservationIgnored private var openedGeneration: Int?
    @ObservationIgnored private var toastCount = 0
    /// A pick with no surface or selectFailed in this long has failed (the Mac's SWITCH_TIMEOUT_MS).
    @ObservationIgnored var switchTimeout: Duration = .seconds(5)
    @ObservationIgnored private var switchSerial = 0
    /// The sound hint shows once per screen visit (one model per visit).
    @ObservationIgnored private var soundHintShown = false
    /// The one way the desktop writes the device pasteboard: only Copy from Mac's copied outcome calls it (DESK-07).
    @ObservationIgnored var writePasteboard: (String) -> Void = DesktopPasteboard.write
    /// A transfer slower than this shows its progress toast until the outcome (UI-SPEC Toasts).
    @ObservationIgnored var clipSlowAfter: Duration = .milliseconds(400)
    @ObservationIgnored private var clipSerial = 0
    /// Zoom events so far: the HUD's id, and (DEBUG) `desktop.zoomEvents`, since the HUD itself lives only 1 s.
    private(set) var zoomCount = 0
    @ObservationIgnored private let touchStore: DesktopTouchModeStore
    /// Success on Back online after Reconnecting, warning on a final state; the key row reads it too (CONTEXT D-22).
    @ObservationIgnored let haptics: any HapticSink
    @ObservationIgnored private let timing: LaunchTiming
    /// A lock was seen and the Mac has not reported unlocked since. Reconnects and backgrounding do not end it.
    @ObservationIgnored private var lockEpisode = false
    /// The sheet presented itself in this episode; after that only the lock card's button opens it.
    @ObservationIgnored private var unlockAutoPresented = false
    /// When the Mac said Portty typed the password, before the state flipped.
    @ObservationIgnored private var byPorttyAt: ContinuousClock.Instant?
    /// The flip that waits for a by_portty message (nil: none waits).
    @ObservationIgnored private var pendingFlip: Int?
    @ObservationIgnored private var flipSerial = 0
    /// After the flip, a by_portty message this soon means Portty unlocked it (the Mac viewer's UNLOCK_WAIT_MS).
    @ObservationIgnored var unlockFlipWait: Duration = .milliseconds(1500)

    /// The HUD hides this long after the gesture's last zoom event.
    static let zoomHUDSeconds = 1.0

    static let soundHint = "Sound is off. Tap Unmute to hear this Mac."

    private static let log = Logger(subsystem: "app.portty.mobile", category: "desktop")

    #if DEBUG
    private static let debugProbe = true
    /// UI rows' dry input (`-uitest-dry-input`): the page keeps every input frame, unlock and paste back from the Mac
    /// and reports a name-free summary instead (run rule 3).
    let dryInput = ProcessInfo.processInfo.arguments.contains("-uitest-dry-input")
    /// The last 40 summaries, for the DEBUG element desktop.inputProbe.
    private(set) var inputProbes: [String] = []
    #else
    private static let debugProbe = false
    #endif

    init(
        host: MacHost, backend: any MacBackend, mode: DesktopMode = .own,
        touchStore: DesktopTouchModeStore = DesktopTouchModeStore(),
        haptics: any HapticSink = LiveHapticSink.shared, timing: LaunchTiming = .shared
    ) {
        self.host = host
        desktopMode = mode
        self.touchStore = touchStore
        self.haptics = haptics
        self.timing = timing
        self.backend = backend
        touchMode = touchStore.mode
        let relay = DesktopSignalRelay(backend: backend, mode: mode)
        self.relay = relay
        hardwareKeys.model = self
        // Both loops live as long as the model. The Mac's frames go to the page in the relay's order.
        let events = relay.events
        Task { [weak self] in
            for await event in events { self?.forward(event) }
        }
        // One consumer keeps the page's opens, frames and closes in order.
        let items = signals.stream
        Task { [weak self] in
            for await item in items {
                switch item {
                case .signalOpen(let n):
                    // An open queued before stop() (or a suspend) must not run after it.
                    guard self?.acceptsOpens == true else { continue }
                    await relay.start(n: n)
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
            post(ViewerOutbound.command(name: "init", json: #"{"debug":\#(Self.debugProbe),"mode":"\#(desktopMode.pageName)"}"#).encode())
            #if DEBUG
            if dryInput { post(ViewerOutbound.command(name: "testMode", json: #"{"dryInput":true}"#).encode()) }
            #endif
            // A loaded (or reloaded) page starts in trackpad mode, outside laptop layout.
            sendTouchMode()
            sendLaptopLayout()
            // A page reloaded in the background or behind a final state (content process crash) must not stream.
            if suspended || isFinal { post(ViewerOutbound.command(name: "suspend", json: "{}").encode()) }
        case .signalOpen(let n):
            // A page reloaded in the background or behind a final state opens nothing; the suspend sent on ready stops it.
            guard acceptsOpens else { return nil }
            generation = n
            signals.continuation.yield(message)
        case .signalSend, .signalClose:
            signals.continuation.yield(message)
        case .check:
            if case .guest(let link) = desktopMode { return await guestCheck(link) }
            // Answered from the last open failure, never from the Mac's /desktop/check (D-05 reconciled).
            guard let failure = await relay.lastOpenFailure else { return DesktopCheckVerdict.retry.rawValue }
            if let final = DesktopOpenVerdict.final(for: failure) { enterFinal(final) }
            return DesktopOpenVerdict.check(for: failure).rawValue
        case .beforeRedial:
            if isGuest {
                let answer = guestPolicy.beforeRedial(tailscaleUp: tailscaleUp())
                perform(answer.actions)
                return answer.verdict
            }
            // A final state never redials on its own (CONTEXT D-06, D-07).
            return isFinal ? "stop" : "go"
        case .event(let name, let json):
            apply(event: name, json: json)
        }
        return nil
    }

    /// The screen went away: no open reaches the Mac until it comes back, and every socket closes.
    func stop() async {
        stopped = true
        generation = nil
        // A no-op once the web view is torn down; otherwise the page drops its client and stops redialling.
        post(ViewerOutbound.command(name: "suspend", json: "{}").encode())
        await relay.closeAll()
    }

    /// The same screen appeared again without being rebuilt (for example a cancelled back swipe that still ran onDisappear).
    func restart() {
        guard stopped else { return }
        stopped = false
        guard !suspended, !isFinal else { return }
        hasPicture = false
        backOnline = false
        macState = nil
        isLocked = false
        resetNotices()
        setStatus(.connecting)
        post(ViewerOutbound.command(name: "resume", json: "{}").encode())
    }

    private func forward(_ event: ViewerOutbound) {
        var event = event
        // D-06: the first 4401 for this page client becomes a redial (1012: the page redials at once and the relay mints
        // afresh on the next open); the page's forked client would otherwise end on it. A second one, with no hello
        // between, is final. Own account only: a guest's 4401 is a link that is gone, and its token cannot be re-minted.
        if case .signalClosed(let n, 4401) = event, !isGuest, !tokenRetryUsed {
            tokenRetryUsed = true
            event = .signalClosed(n: n, code: 1012)
        }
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
        if isGuest {
            // The own-account tables below never see a guest's closes: its endings are GuestEndReason's.
            if case .signalOpened(let n) = event { guestPolicy.opened(n: n) }
            if case .signalClosed(let n, let code) = event {
                perform(guestPolicy.relayClosed(n: n, code: code, reason: "", tailscaleUp: tailscaleUp()))
            }
            return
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
                if status.isReconnecting {
                    backOnline = true
                    haptics.success()
                }
                setStatus(.live)
            case .reconnecting, .unreachable:
                setStatus(page == .reconnecting ? .reconnecting : .unreachable)
                // What the Mac said about unlocking is stale; the next connection says it afresh (the Mac viewer).
                unlockStatus = nil
                unlockStatusAt = nil
            case .tokenRejected: enterFinal(.refused)
            case .desktopOff: enterFinal(.desktopOff)
            case .otherAccount: enterFinal(.otherAccount)
            case .unknown: break
            }
        case .picture(let on):
            // Launch to live ends at a desktop surface's first video frame (CONTEXT D-18); timing logs only once.
            if on, !hasPicture { timing.firstFrame(kind: "desktop") }
            hasPicture = on
            // A picture proves the path; the watcher of the connection that blocked never clears on its own.
            if on { localNetworkBlocked = false }
            #if GUEST_LINKS
            // A guest's first picture after admission says they are in (it stands in for the sound hint).
            if on, isGuest, !soundHintShown {
                soundHintShown = true
                return showToast(GuestCopy.youreIn, seconds: 3)
            }
            #endif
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
            #if GUEST_LINKS
            if isGuest {
                // The chrome follows the latest grant; a new control grant switches to Control at once (UI-SPEC U-17).
                if rights.control, self.rights?.control != true { chosenMode = nil }
                if let text = GuestCopy.rightsToast(from: self.rights, to: rights) { showToast(text, seconds: 3) }
            }
            #endif
            self.rights = rights
            // A hello proves the capability works: a later 4401 may be re-minted once more.
            tokenRetryUsed = false
            sendMode()
            sendTouchMode()
            presentUnlockOnce()
        case .surface(let new):
            surfaceChanged(new)
        case .surfaces(let list):
            surfaceList = .ready(list)
        case .surfacesFailed:
            surfaceList = .failed
        case .selectFailed:
            switchFailed(nil)
        case .inputBlocked(let reason):
            #if GUEST_LINKS
            // The page throttles this to once per 10 s; a guest without control asks the person at the Mac.
            if isGuest, reason == "viewOnly", rights?.control != true { return showToast(GuestCopy.viewOnlyTap, seconds: 3) }
            #endif
            if let toast = DesktopPresentation.blockedInputToast(reason) { showToast(toast.text, seconds: toast.seconds) }
        case .clip(let op, let outcome, let text):
            // Only the outcome of the transfer the user started; a late one after a reset is dropped.
            guard clipTransfer == op else { return }
            clipTransfer = nil
            if op == .copy, outcome == .copied, let text { writePasteboard(text) }
            let toast = Self.clipToast(op, outcome)
            showToast(toast.text, seconds: toast.seconds)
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
        case .state(let state, let locked):
            macState = state
            lockChanged(locked, state: state)
        case .unlock(let status):
            unlockSentAt = nil
            guard status.state == .unlocked else {
                unlockStatus = status
                unlockStatusAt = .now
                return
            }
            // Success shows when the state flips; this only says who typed it (the Mac viewer's rule).
            guard status.byPortty else { return }
            if pendingFlip != nil {
                pendingFlip = nil
                showUnlockedToast(byPortty: true)
            } else {
                byPorttyAt = .now
            }
        case .zoom(let scale, let fit):
            zoomScale = scale
            zoomCount += 1
            zoomHUD = DesktopZoomHUD(
                id: zoomCount, text: fit ? "Fit" : "\(scale.formatted(.number.precision(.fractionLength(1))))×")
        case .stageTap:
            showToast(DesktopPresentation.stageTapToast, seconds: 3)
        case .needsPlay:
            // The page's play() was refused; WebKit runs native's call into the page as a user gesture, so play now starts.
            post(ViewerOutbound.command(name: "play", json: "{}").encode())
        case .admission(let state):
            guard isGuest else { return }
            guestAdmission = state
            guestPolicy.admission(state)
        case .lease(let lease):
            guard isGuest else { return }
            guestLease = lease
        case .guestFinal(let reason):
            guard isGuest else { return }
            perform(guestPolicy.pageFinal(reason: reason))
        case .probe(let probe):
            self.probe = probe
        #if DEBUG
        case .inputProbe(let summary):
            inputProbes = Array((inputProbes + [summary]).suffix(40))
        #else
        case .inputProbe:
            break
        #endif
        case .unknown:
            break
        }
    }

    static let demoSoundNote = "Sound isn't available in Demo Mode."
    static let demoClipboardNote =
        "Clipboard isn't connected in Demo Mode. With a real Mac, this moves text between this device and the Mac."

    /// The Sound button: the page answers with a sound event (CONTEXT D-12). Demo Mode has no sound: a note instead.
    func toggleSound() {
        if isDemo, !soundOn { return showToast(Self.demoSoundNote, seconds: 3) }
        post(ViewerOutbound.command(name: soundOn ? "mute" : "unmute", json: "{}").encode())
    }

    /// The native pointer layer's right click at a stage point. The page gates it (View Only and a locked Mac show their
    /// notice), so it is posted in every mode.
    func secondaryClick(at point: CGPoint) {
        post(ViewerOutbound.command(name: "secondaryClick", json: #"{"x":\#(Double(point.x)),"y":\#(Double(point.y))}"#).encode())
    }

    enum ZoomPhase: String {
        case began, changed, ended
    }

    /// A trackpad pinch from the native pointer layer: the page zooms as for a touch pinch, in View Only too (D-17).
    func zoomGesture(phase: ZoomPhase, scale: CGFloat, at point: CGPoint) {
        let json = #"{"phase":"\#(phase.rawValue)","scale":\#(Double(scale)),"x":\#(Double(point.x)),"y":\#(Double(point.y))}"#
        post(ViewerOutbound.command(name: "zoomGesture", json: json).encode())
    }

    /// Desktop Options > Fit to Screen: the page animates to 1x and answers with a zoom event.
    func fitToScreen() {
        post(ViewerOutbound.command(name: "fit", json: "{}").encode())
    }

    func clearZoomHUD(_ id: Int) {
        if zoomHUD?.id == id { zoomHUD = nil }
    }

    /// Desktop Options > Mode; Control only with the control right.
    func setMode(_ new: DesktopControlMode) {
        guard new == .view || rights?.control == true else { return }
        chosenMode = new
        sendMode()
    }

    private func sendMode() {
        post(ViewerOutbound.command(name: "mode", json: #"{"mode":"\#(mode.rawValue)"}"#).encode())
        // View Only takes the keyboard away with the toggle (CONTEXT D-20), and ends key capture.
        if mode == .view, keyboardUp { setKeyboard(false) }
        if mode == .view { releaseCapture(reason: .viewOnly) }
    }

    /// Typed text from the soft keyboard; the page encodes it (CONTEXT D-13).
    func sendText(_ text: String, mods: DesktopModifiers = []) {
        sendInput("text", ["s": text, "mods": mods.codes])
    }

    /// One key tap (Backspace, Return, the key row's keys) with the armed modifiers; the page encodes it.
    func sendKey(_ code: String, mods: DesktopModifiers = []) {
        sendInput("key", ["code": code, "mods": mods.codes])
    }

    /// Hardware keys may go to the Mac: Control, and the Mac not locked.
    var canSendKeys: Bool { mode == .control && !isLocked }

    /// Capture Keyboard (plan 04-12's controls call this): hides the soft keyboard and gives the capture view the keys.
    func startCapture() {
        guard canSendKeys, !captureKeyboard else { return }
        captureKeyboard = true
        if keyboardUp { setKeyboard(false) }
        claimKeys()
    }

    /// The one way capture ends: the chord, the pill and Release Keyboard (plan 04-12), and every automatic release.
    /// The page sends RELEASE so nothing stays held on the Mac; with capture off this still lets go of held keys.
    func releaseCapture(reason: KeyReleaseReason) {
        let wasCapturing = captureKeyboard
        guard wasCapturing || hardwareKeys.holding else { return }
        captureKeyboard = false
        hardwareKeys.reset()
        post(ViewerOutbound.command(name: "releaseKeys", json: #"{"reason":"\#(reason.rawValue)"}"#).encode())
        if wasCapturing, reason == .blur || reason == .hidden { releasedWhileUnfocused = true }
    }

    /// Capture Keyboard is offered on the iPad idiom only (UI-SPEC U-05); tests set it.
    @ObservationIgnored var isPad = UIDevice.current.userInterfaceIdiom == .pad
    @ObservationIgnored private var lastCmdHint: ContinuousClock.Instant?

    static let releasedToast = "Keyboard released when this window lost focus."
    static let cmdHintToast = "Cmd shortcuts work in Portty here. Turn on Capture Keyboard in Desktop Options to send them to the Mac."

    /// A Cmd chord with no app command and capture off (KeyCaptureRules.showsCmdHint): the hint, at most once per 10 s, iPad.
    func cmdHint() {
        guard isPad else { return }
        let now = hardwareKeys.now()
        if let last = lastCmdHint, now - last < .seconds(10) { return }
        lastCmdHint = now
        showToast(Self.cmdHintToast, seconds: 3)
    }

    /// The window is key again: after an automatic release the notice shows once (UI-SPEC).
    func windowBecameKey() {
        guard releasedWhileUnfocused else { return }
        releasedWhileUnfocused = false
        showToast(Self.releasedToast, seconds: 3)
    }

    /// A hardware key dropped in View Only or on a locked Mac: the page shows its notice (throttled there).
    func keyBlocked() {
        post(ViewerOutbound.command(name: "keyBlocked", json: "{}").encode())
    }

    /// A hardware key down or up for the page's Mac encoder (CONTEXT D-14). The payload may be the Mac's password typed
    /// at its lock screen: it is posted to the page only, never logged or kept.
    func keyEvent(code: String, key: String, down: Bool, repeat isRepeat: Bool, mods: KeyMods) {
        sendInput("keyEvent", [
            "code": code, "key": key, "down": down, "repeat": isRepeat, "shift": mods.shift, "ctrl": mods.ctrl,
            "alt": mods.alt, "meta": mods.meta, "caps": mods.caps,
        ])
    }

    /// The Send Keys menus (key row, iPad toolbar, iPhone Desktop Options); nil hides them (View Only, no control right).
    var sendKeys: SendKeysAvailability? {
        let item = availability(.sendKeys)
        guard !item.hidden, mode == .control else { return nil }
        // Locked or Reconnecting greys everything (the Mac's barAvailability); a window share too, with its caption.
        let windowShare = surface?.kind == .window
        return SendKeysAvailability(enabled: !item.disabled && !windowShare, caption: windowShare ? Self.windowShareCaption : nil)
    }

    static let windowShareCaption = "Not available in a window share. Show a display to use these."

    /// The Lock This Mac alert's copy (UI-SPEC Destructive confirmation).
    static let lockAlert = (
        title: "Lock This Mac", message: "The Mac will lock. To unlock it from here, you'll need the Mac's password.",
        confirm: "Lock Screen", cancel: "Don't Lock")

    /// Whether this Mac reported the item's action as turned off (its menu item is disabled with `offCaption`).
    /// The map rides in each hello's rights, so it belongs to this connection and a hello without it restores defaults.
    func isOff(_ chord: SendKeysChord) -> Bool { chord.resolve(rights?.shortcuts) == .off }

    /// A Send Keys item: this Mac's chord at once, except Lock Screen..., which asks first. An off item sends nothing.
    func sendKeys(_ chord: SendKeysChord) {
        guard sendKeys?.enabled == true, !isOff(chord) else { return }
        guard chord == .lockScreen else { return send(chord) }
        if offersLockScreen { confirmingLock = true }
    }

    /// The Lock This Mac alert's Lock Screen button. A window share never sends it, even from an alert already up.
    func confirmLock() {
        confirmingLock = false
        guard sendKeys?.enabled == true, offersLockScreen else { return }
        send(.lockScreen)
    }

    private func send(_ chord: SendKeysChord) {
        guard case .send(let codes) = chord.resolve(rights?.shortcuts) else { return }
        sendInput("chord", ["codes": codes])
    }

    static let unlockedByPortty = "Mac unlocked. It locks again after you disconnect."

    /// The Unlock This Mac sheet's one send: the password goes to the page as this command's single argument and is
    /// not kept here (no property, no log). The page sends it on the data channel and zeroes its bytes (CONTEXT D-21).
    /// Returns whether it sent; the sheet keeps the typed password when it did not.
    @discardableResult
    func sendUnlock(_ password: String) -> Bool {
        // The sheet's own rule, checked again: nothing goes during a countdown, the pause or a send in flight.
        guard canUnlock, isLocked, !password.isEmpty, !unlockLine(at: .now).blocksUnlock else { return false }
        // Demo Mode accepts any password and drops it here: the page gets demoUnlock with no payload (CONTEXT D-09).
        if isDemo {
            post(ViewerOutbound.command(name: "demoUnlock", json: "{}").encode())
            unlockSentAt = .now
            return true
        }
        // A one-string dictionary always serializes.
        let json = try! JSONSerialization.data(withJSONObject: ["password": password])
        post(ViewerOutbound.command(name: "unlock", json: String(decoding: json, as: UTF8.self)).encode())
        unlockSentAt = .now
        return true
    }

    /// The sheet's line under the field at `now` (the Mac panel's rules, UnlockPresentation).
    func unlockLine(at now: ContinuousClock.Instant) -> UnlockLine {
        UnlockPresentation.line(
            status: unlockStatus, statusAt: unlockStatusAt, sentAt: unlockSentAt,
            // Until this connection's state says locked (after a background, a reload or Try Again), nothing can be sent.
            reconnecting: status.isReconnecting || !isLocked, now: now, demo: isDemo)
    }

    private func presentUnlockOnce() {
        guard isLocked, canUnlock, !unlockAutoPresented, !isFinal else { return }
        unlockAutoPresented = true
        showingUnlock = true
    }

    /// A lock starts an episode; the Mac reporting itself unlocked ends it (CONTEXT D-21).
    private func lockChanged(_ locked: Bool, state: DesktopMacState) {
        isLocked = locked
        if locked {
            releaseCapture(reason: .lock)
            if !lockEpisode { announceLock("Mac locked") }
            lockEpisode = true
            byPorttyAt = nil
            pendingFlip = nil
            presentUnlockOnce()
            return
        }
        guard lockEpisode else { return }
        lockEpisode = false
        announceLock("Mac unlocked")
        unlockAutoPresented = false
        showingUnlock = false
        unlockStatus = nil
        unlockStatusAt = nil
        unlockSentAt = nil
        // Only a picture state is a flip, as in the Mac viewer; a by_portty message within 10 s means Portty typed it,
        // otherwise one is waited for briefly before saying the Mac was unlocked at its keyboard.
        guard state == .streaming || state == .idle else { return }
        if let at = byPorttyAt, ContinuousClock.now - at < .seconds(10) {
            byPorttyAt = nil
            return showUnlockedToast(byPortty: true)
        }
        byPorttyAt = nil
        flipSerial += 1
        let serial = flipSerial
        pendingFlip = serial
        let wait = unlockFlipWait
        Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard let self, self.pendingFlip == serial else { return }
            self.pendingFlip = nil
            self.showUnlockedToast(byPortty: false)
        }
    }

    private func announceLock(_ text: String) {
        lockAnnouncement = DesktopToast(id: (lockAnnouncement?.id ?? 0) + 1, text: text, seconds: 0)
    }

    private func showUnlockedToast(byPortty: Bool) {
        showToast(byPortty ? Self.unlockedByPortty : "Mac unlocked", seconds: byPortty ? 5 : 3)
    }

    /// Keys only in Control; the page's own gate also drops them while locked or not streaming.
    private func sendInput(_ name: String, _ fields: [String: Any]) {
        guard mode == .control else { return }
        // Strings, string arrays and booleans always serialize.
        let json = try! JSONSerialization.data(withJSONObject: fields)
        post(ViewerOutbound.command(name: name, json: String(decoding: json, as: UTF8.self)).encode())
    }

    /// Each touch mode's toast (UI-SPEC Toasts), shown 3 s when the user switches.
    static func touchModeToast(_ mode: DesktopTouchMode) -> String {
        switch mode {
        case .trackpad: "Trackpad: drag to move the pointer, tap to click."
        case .direct: "Direct touch: tap where you want to click."
        }
    }

    /// Desktop Options > Touch: applies at once, is remembered on this device, and says what fingers now do.
    func setTouchMode(_ new: DesktopTouchMode) {
        guard new != touchMode else { return }
        touchMode = new
        touchStore.mode = new
        sendTouchMode()
        showToast(Self.touchModeToast(new), seconds: 3)
    }

    /// Laptop mode's page layout (Phase 6 D-14): the stage, pad and fold rects from DesktopScreen, nil outside laptop.
    @ObservationIgnored private(set) var laptopLayout: DesktopLaptopLayout?

    func setLaptopLayout(_ layout: DesktopLaptopLayout?) {
        guard layout != laptopLayout else { return }
        laptopLayout = layout
        sendLaptopLayout()
    }

    private func sendLaptopLayout() {
        post(ViewerOutbound.command(name: "laptopLayout", json: laptopLayout?.json ?? #"{"on":false}"#).encode())
    }

    private func sendTouchMode() {
        post(ViewerOutbound.command(name: "touchMode", json: #"{"mode":"\#(touchMode.rawValue)"}"#).encode())
    }

    /// The Mac viewer's availability rules, from this connection's state.
    func availability(_ item: DesktopBarItem) -> DesktopItemAvailability {
        DesktopBarAvailability.availability(item, barState)
    }

    /// Send Keys offers Lock Screen... (never to a guest).
    var offersLockScreen: Bool { DesktopBarAvailability.offersLockScreen(barState) }

    /// A guest's chrome is a pure function of its latest rights message, never of "guest means view-only".
    private var barState: DesktopBarState {
        DesktopBarState(
            locked: isLocked, reconnecting: status.isReconnecting, switching: switching != nil, mode: mode,
            canSurface: rights?.surface == true, canClipboard: rights?.clipboard == true,
            canControl: rights?.control == true, guest: isGuest)
    }

    /// The Show menu's label: the current surface, or the fallback before the first surface (or for an empty name).
    var showLabel: String {
        if switching != nil { return "Switching..." }
        guard let name = surface?.name, !name.isEmpty else { return "Shared screen" }
        return name
    }

    /// The Show menu opened.
    func requestSurfaces() {
        surfaceList = .loading
        post(ViewerOutbound.command(name: "surfaces", json: "{}").encode())
    }

    /// A pick from the Show menu, one at a time.
    func select(_ kind: DesktopSurfaceKind, id: Int, name: String) {
        guard switching == nil, surface?.kind != kind || surface?.id != id else { return }
        switchSerial += 1
        let previous = surface?.name ?? ""
        let pick = SurfacePick(
            serial: switchSerial, kind: kind, id: id, name: name, previous: previous.isEmpty ? "the main display" : previous)
        switching = pick
        post(ViewerOutbound.command(name: "select", json: #"{"kind":"\#(kind.rawValue)","id":\#(id)}"#).encode())
        let timeout = switchTimeout
        Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.switchFailed(pick)
        }
    }

    /// The pick did not happen: the previous surface stays and the user is told (nil: whichever pick is in flight).
    private func switchFailed(_ pick: SurfacePick?) {
        guard let current = switching, pick == nil || pick == current else { return }
        switching = nil
        showToast("Couldn't switch to \(current.name). Still showing \(current.previous).", seconds: 5)
    }

    private func surfaceChanged(_ new: DesktopSurface) {
        let previous = surface
        surface = new
        if let pick = switching, new.reason != .none || (new.kind == pick.kind && new.id == pick.id) { switching = nil }
        switch new.reason {
        case .windowClosed:
            showToast("The shared window closed. Showing the main display.", seconds: 5)
        case .displayGone:
            showToast("The shared display disconnected. Showing the main display.", seconds: 5)
        case .none:
            guard let previous, previous.kind != new.kind || previous.id != new.id else { return }
            showToast(new.kind == .display && new.name == "Main Display" ? "Showing the main display" : "Showing \(showLabel)")
        }
    }

    /// Copy from Mac, from the Clipboard popover only (CONTEXT D-19). The page answers with one clip event.
    func copyFromMac() {
        if isDemo { return showToast(Self.demoClipboardNote, seconds: 5) }
        let clipboard = availability(.clipboard)
        guard clipTransfer == nil, !clipboard.hidden, !clipboard.disabled else { return }
        beginClip(.copy, progress: "Copying from the Mac...")
        post(ViewerOutbound.command(name: "copyFromMac", json: "{}").encode())
    }

    private func beginClip(_ op: DesktopClipOp, progress: String) {
        clipSerial += 1
        let serial = clipSerial
        clipTransfer = op
        let delay = clipSlowAfter
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, self.clipSerial == serial, self.clipTransfer != nil else { return }
            self.showToast(progress, seconds: .infinity)
        }
    }

    /// Paste to Mac, from the system paste control only: iOS hands over the text on the user's tap (CONTEXT D-19).
    /// Empty or over the Mac's 1 MiB limit sends nothing; the page chunks the rest (16 KiB, 20 s).
    func pasteToMac(_ text: String) {
        // Demo Mode never reads or writes the pasteboard; the text from the paste control is dropped.
        if isDemo { return showToast(Self.demoClipboardNote, seconds: 5) }
        let clipboard = availability(.clipboard)
        guard clipTransfer == nil, !clipboard.hidden, !clipboard.disabled, mode == .control else { return }
        let bytes = text.utf8.count
        if bytes == 0 || bytes > Self.clipMaxBytes {
            let toast = Self.clipToast(.paste, bytes == 0 ? .empty : .tooLarge)
            return showToast(toast.text, seconds: toast.seconds)
        }
        beginClip(.paste, progress: "Sending to the Mac...")
        // A one-string dictionary always serializes.
        let json = try! JSONSerialization.data(withJSONObject: ["text": text])
        post(ViewerOutbound.command(name: "pasteToMac", json: String(decoding: json, as: UTF8.self)).encode())
    }

    /// The Mac's limit on clipboard text (CLIP_MAX_BYTES in the forked client).
    static let clipMaxBytes = 1 << 20

    /// Each outcome's toast (UI-SPEC Toasts): 3 s, failures and the longer notes 5 s.
    static func clipToast(_ op: DesktopClipOp, _ outcome: DesktopClipOutcome) -> (text: String, seconds: Double) {
        switch (op, outcome) {
        case (.copy, .copied): ("Copied from Mac", 3)
        case (.copy, .empty): ("The Mac's clipboard has no text", 3)
        case (.copy, .hidden): ("The Mac's clipboard holds a hidden item, such as a password. It wasn't copied.", 5)
        case (.copy, .approval): ("Waiting for approval at the Mac. macOS is asking before Portty reads its clipboard.", 5)
        case (.copy, .tooLarge): ("The Mac's clipboard text is too large to copy (limit 1 MB).", 5)
        case (.copy, _): ("Couldn't copy from the Mac. Try again.", 5)
        case (.paste, .sent): ("Sent to the Mac's clipboard. Tap Cmd, then type v to paste it there.", 5)
        case (.paste, .empty): ("Your clipboard has no text", 3)
        case (.paste, .tooLarge): ("Your clipboard text is too large to send (limit 1 MB).", 5)
        case (.paste, _): ("Couldn't send to the Mac. Try again.", 5)
        }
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
        // A guest's Reconnect: one new connection only after an ending (each one may ask the Mac's owner to Admit).
        if isGuest { return perform(guestPolicy.reconnect()) }
        guard isFinal else { return wake(.foreground) }
        macState = nil
        isLocked = false
        resetNotices()
        setStatus(.connecting)
        post(ViewerOutbound.command(name: "resume", json: "{}").encode())
    }

    /// The page stops for good: suspend drops its client, so nothing redials and Try Again's resume builds a new one.
    private func enterFinal(_ final: DesktopFinalState) {
        guard !isFinal else { return }
        hasPicture = false
        backOnline = false
        showingUnlock = false
        resetNotices()
        setStatus(.final(final))
        haptics.warning()
        post(ViewerOutbound.command(name: "suspend", json: "{}").encode())
    }

    /// Native's check for a guest page: from the relay's last open failure, or /desktop/guest/check when it has no HTTP
    /// status (D-14). Always retry: an ending suspends the page, and otherwise its next beforeRedial decides.
    private func guestCheck(_ link: GuestLink) async -> String {
        var actions = guestPolicy.openFailed(await relay.lastOpenFailure, tailscaleUp: tailscaleUp())
        if actions == [.askCheck] {
            // LiveMacBackend gives the check its 5 s timeout; a throw is no answer.
            actions = guestPolicy.checkResult(try? await backend.guestCheck(link: link))
        }
        perform(actions)
        return DesktopCheckVerdict.retry.rawValue
    }

    /// Carries out the guest policy's actions; guestEnded always mirrors the policy.
    private func perform(_ actions: [GuestAction]) {
        guestEnded = guestPolicy.ended
        for action in actions {
            switch action {
            case .suspendPage:
                post(ViewerOutbound.command(name: "suspend", json: "{}").encode())
                hasPicture = false
                backOnline = false
                showingUnlock = false
                soundOn = false
                releaseCapture(reason: .disconnect)
                resetNotices()
            case .resumePage:
                guestAdmission = nil
                // The new connection's first picture says You're in again.
                soundHintShown = false
                macState = nil
                isLocked = false
                resetNotices()
                setStatus(.connecting)
                post(ViewerOutbound.command(name: "resume", json: "{}").encode())
            case .closeRelay:
                Task { await relay.closeAll() }
            case .announce:
                haptics.warning()
            case .askCheck:
                break // only guestCheck asks, and it runs the check itself
            }
        }
    }

    /// Foreground or a network change: the page's client probes or redials at once.
    func wake(_ signal: WakeSignal) {
        guard !suspended else { return }
        post(ViewerOutbound.command(name: "wake", json: #"{"reason":"external"}"#).encode())
    }

    /// Background suspends the page (its peer connection closes, so the Mac stops encoding); the next active phase
    /// resumes it with a fresh client. Inactive changes nothing (RESEARCH Pitfall 11).
    func scene(_ phase: ScenePhase) {
        if isGuest { return guestScene(phase) }
        switch phase {
        case .background:
            // A final state stays put: a resume would start the retries it ended.
            guard !suspended, !isFinal else { return }
            // Before the page's client stops, so its RELEASE still reaches the Mac.
            releaseCapture(reason: .hidden)
            suspended = true
            post(ViewerOutbound.command(name: "suspend", json: "{}").encode())
            hasPicture = false
            backOnline = false
            macState = nil
            isLocked = false
            resetNotices()
            setStatus(.connecting)
        case .active:
            // Back from the background the window may not post didBecomeKey (it never resigned): the notice shows here.
            windowBecameKey()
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

    /// A guest is not redialled after the background: the user sees why and reconnects (CONTEXT D-16).
    private func guestScene(_ phase: ScenePhase) {
        switch phase {
        case .background:
            // Before the page's client stops, so its RELEASE still reaches the Mac.
            releaseCapture(reason: .hidden)
            perform(guestPolicy.sceneBackgrounded())
        case .active:
            windowBecameKey()
            perform(guestPolicy.sceneActive())
        default:
            break
        }
    }

    /// The web content process died; ViewerWebHost reloads the page, which starts its own handshake (Pitfall 14).
    func contentProcessTerminated() {
        // The reloaded page starts at Fit.
        zoomScale = 1
        zoomHUD = nil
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
        guestLease = nil
        localNetworkBlocked = false
        macAnswered = false
        openedGeneration = nil
        switching = nil
        // The page's next client asks afresh: the next 4401 may be re-minted again (D-06).
        tokenRetryUsed = false
        // What the Mac said about unlocking belongs to the old client; the next one says it afresh.
        unlockStatus = nil
        unlockStatusAt = nil
        unlockSentAt = nil
        // The page's client is gone, and with it the transfer; its progress toast goes too.
        clipTransfer = nil
        if toast?.seconds == .infinity { toast = nil }
    }

    /// The page may open signalling only while the screen is visible, in the foreground and not in a final state.
    private var acceptsOpens: Bool { !suspended && !isFinal && !stopped }

    var isGuest: Bool {
        if case .guest = desktopMode { return true }
        return false
    }

    private var isDemo: Bool { desktopMode == .demo }

    /// An own-account final state, or a guest ending.
    private var isFinal: Bool {
        if case .final = status { return true }
        return guestEnded != nil
    }

    private func setStatus(_ new: Status) {
        // A drop or a final state ends key capture (CONTEXT D-15).
        switch new {
        case .reconnecting, .unreachable, .final: releaseCapture(reason: .disconnect)
        case .connecting, .live: break
        }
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
