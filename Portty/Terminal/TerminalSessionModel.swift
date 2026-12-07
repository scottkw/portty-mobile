import Foundation
import Observation
import OSLog
import PorttyKit
import SwiftTerm
import UIKit

/// One terminal session, driven by a RelayConnection: it reconnects and resumes on its own, mints a fresh capability
/// per connect (inside the relay), feeds SwiftTerm and sends what the user types. A pure grid follower: the Mac owns
/// the grid and this viewer only claims it on an explicit user action. Nothing about the session is written to disk.
@MainActor @Observable
final class TerminalSessionModel: TerminalViewDelegate {
    enum Status: Equatable {
        case connecting
        case live
        case reconnecting
        case final(FinalState)
    }

    private(set) var status = Status.connecting
    /// Whether any output was ever shown; the connecting overlay is for a first open only.
    private(set) var hasRendered = false
    private(set) var hostGrid: GridSize?
    private(set) var isReadOnly = false
    private(set) var macFont: TerminalFont?
    private(set) var fontSize: Int
    private(set) var bannerVisible = false
    private(set) var stillTrying = false
    /// True from a reconnect that showed the banner until the screen dismisses the "Back online" confirmation.
    var backOnline = false
    /// A short confirmation ("Copied"); the screen clears it after 1.5 s.
    var toast: String?
    /// The socket closed before the Mac confirmed a paste; stays until `dismissPasteWarning()`.
    private(set) var pasteWarning = false
    /// Whether the terminal is first responder, for the toolbar keyboard toggle.
    private(set) var keyboardShown = false
    /// The terminal took focus on its first appearance; a later rebuild (a Duo fold) never raises a hidden keyboard.
    @ObservationIgnored var hasAutoFocused = false
    /// The user scrolled back into the scrollback; the screen shows Jump to Bottom.
    private(set) var showsJumpToBottom = false
    /// Session ended, and the user chose Show Last Screen.
    var showsLastScreen = false
    private(set) var prefersDarkChrome = false
    /// "{n} pt" while pinching, then "{cols} × {rows}" for a second after the claim is sent.
    private(set) var pinchHUD: String?
    /// Bumped by Find in Scrollback (Cmd+F); the screen opens the find bar with its field focused.
    private(set) var findRequests = 0
    /// Between `run()` and `stop()`; the store wakes only running sessions.
    @ObservationIgnored private(set) var isRunning = false

    let route: SessionRoute

    var presentation: TerminalPresentation {
        .make(
            status: status, hasRendered: hasRendered, isReadOnly: isReadOnly, bannerVisible: bannerVisible,
            stillTrying: stillTrying, sessionName: route.sessionName, backOnline: backOnline,
            showsLastScreen: showsLastScreen)
    }

    @ObservationIgnored let terminalView = PorttyTerminalView(frame: .zero)
    @ObservationIgnored let container: GridScrollContainer
    @ObservationIgnored var pasteboard = UIPasteboard.general
    @ObservationIgnored private let relay: RelayConnection
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var palette = TerminalPalette.light
    @ObservationIgnored private var bannerWasShown = false
    @ObservationIgnored private let activity: ActivityCenter
    @ObservationIgnored private let haptics: any HapticSink
    /// When the relay last opened; activity just after it is the replay of history, not news.
    @ObservationIgnored private var liveSince: ContinuousClock.Instant?
    @ObservationIgnored private var progressRule = ProgressBannerRule()
    /// Keeps the OSC 9 observation alive for the model's life.
    @ObservationIgnored private var oscObservation: TerminalOscObservation?
    @ObservationIgnored private let outbound = AsyncStream<Outbound>.makeStream()

    private enum Outbound: Sendable {
        case input(Data)
        case claim(GridSize)
        case paste(Data)
    }

    private static let log = Logger(subsystem: "app.portty.mobile", category: "terminal")
    /// Remote clipboard writes above this are dropped (RESEARCH A10).
    static let clipboardLimit = 1 << 20
    /// Bells and program messages that arrive this soon after the relay opens come from the replay (the relay opens
    /// only once the replay is fed, but SwiftTerm hands them over asynchronously), so they show no banner.
    static let replayGrace = Duration.milliseconds(500)

    var surface: SurfaceRef { SurfaceRef(host: route.host, kind: .session(id: route.sessionID)) }

    convenience init(
        route: SessionRoute, backend: any MacBackend, defaults: UserDefaults = .standard, activity: ActivityCenter = .shared,
        haptics: any HapticSink = LiveHapticSink.shared
    ) {
        self.init(
            route: route, relay: RelayConnection(backend: backend, sessionID: route.sessionID), defaults: defaults,
            activity: activity, haptics: haptics)
    }

    init(
        route: SessionRoute, relay: RelayConnection, defaults: UserDefaults = .standard, activity: ActivityCenter = .shared,
        haptics: any HapticSink = LiveHapticSink.shared
    ) {
        self.route = route
        self.relay = relay
        self.defaults = defaults
        self.activity = activity
        self.haptics = haptics
        fontSize = TerminalFontSize.effectiveSize(macSize: nil, defaults: defaults)
        container = GridScrollContainer(terminalView: terminalView)
        terminalView.terminalDelegate = self
        terminalView.keyBar = KeyBar(terminalView: terminalView, haptics: haptics)
        terminalView.laptopKeyBar = KeyBar(terminalView: terminalView, haptics: haptics)
        terminalView.onBlockedInput = { [weak self] in self?.toast = "This session is read-only." }
        terminalView.onCopied = { [weak self] in self?.toast = "Copied" }
        terminalView.onPaste = { [weak self] bytes in
            self?.container.resumeAutoFollow()
            self?.outbound.continuation.yield(.paste(bytes))
        }
        terminalView.onFocusChanged = { [weak self] focused in
            self?.keyboardShown = focused
            self?.container.terminalFocusChanged(focused)
        }
        terminalView.onMouseReportingChanged = { [weak self] active in self?.container.mouseReportingActive = active }
        terminalView.font = TerminalTheme.font(macFamily: nil, size: fontSize)
        // Web viewer parity (RESEARCH Pattern 12).
        terminalView.changeScrollback(10_000)
        applyAppearance(UITraitCollection.current.userInterfaceStyle)
        container.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { [weak self] (view: GridScrollContainer, _: UITraitCollection) in
            self?.applyAppearance(view.traitCollection.userInterfaceStyle)
        }
        container.onPinchProgress = { [weak self] size in self?.pinchHUD = size.map { "\($0) pt" } }
        container.onPinchEnded = { [weak self] size in self?.pinchEnded(fontSize: size) }
        // Passive: SwiftTerm still draws its own 9;4 progress bar (RESEARCH Q3, Pattern 5).
        oscObservation = terminalView.observeOscEvents(codes: [9]) { [weak self] event in
            let payload = event.payload
            Task { @MainActor in
                guard let self, self.acceptsActivity else { return }
                self.handleOSC9(payload)
            }
        }

        // Both loops live as long as the model: cancelling a task that iterates an AsyncStream ends the stream, and
        // the same model is reopened from the session store.
        let events = relay.events
        Task { [weak self] in
            for await event in events { self?.handle(event) }
        }
        // One sender keeps typed bytes, pastes and claims in order. A paste holds the queue until the Mac confirms it.
        let items = outbound.stream
        Task { [weak self, relay] in
            for await item in items {
                switch item {
                case .input(let data): _ = await relay.send(input: data)
                case .claim(let grid): _ = await relay.claim(cols: UInt16(grid.cols), rows: UInt16(grid.rows))
                case .paste(let data):
                    // Never resent: the Mac may already have run part of it.
                    if await relay.paste(data) == .mayBeIncomplete { self?.pasteWarning = true }
                }
            }
        }
    }

    deinit { outbound.continuation.finish() }

    /// Starts (or restarts) the connection. Returns at once; the relay keeps the session up until `stop()`.
    func run() async {
        isRunning = true
        await relay.start()
    }

    /// Closes the connection. The view and its content stay, so reopening shows the last screen at once.
    func stop() async {
        isRunning = false
        await relay.stop()
    }

    func wake(_ signal: WakeSignal) async {
        await relay.wake(signal)
    }

    /// Reconnect Session (account mismatch only): a user-driven restart after a final state.
    func reconnect() {
        isRunning = true
        Task { await relay.start() }
    }

    func handle(_ event: RelayEvent) {
        switch event {
        case .state(let state):
            switch state {
            case .connecting, .stopped:
                // A stopped relay must never sit under "Live" (WR-01): typing would go nowhere.
                status = .connecting
                showsLastScreen = false
            case .open:
                status = .live
                liveSince = .now
                if bannerWasShown {
                    backOnline = true
                    haptics.success()
                }
                bannerWasShown = false
            case .reconnecting:
                status = .reconnecting
            case .final(let reason):
                status = .final(reason)
                bannerWasShown = false
                haptics.warning()
                _ = terminalView.resignFirstResponder()
            }
        case .output(let payload):
            terminalView.feed(byteArray: ArraySlice(payload))
            if !hasRendered { LaunchTiming.shared.firstFrame(kind: "terminal") }
            hasRendered = true
            container.outputDidArrive()
        case .grid(let cols, let rows):
            // Bounded to 1...1000 per axis by ServerFrame.decode.
            let grid = GridSize(cols: Int(cols), rows: Int(rows))
            hostGrid = grid
            container.applyHostGrid(grid)
        case .resetEmulator:
            terminalView.resetToInitialState()
            // A reset clears colours (RESEARCH Pattern 10).
            applyPalette()
        case .sessionInfo(let info):
            isReadOnly = info.isReadOnly
            terminalView.isReadOnly = isReadOnly
            if isReadOnly { _ = terminalView.resignFirstResponder() }
        case .terminalFont(let font):
            macFont = font
            applyFont(TerminalFontSize.effectiveSize(macSize: font?.size, defaults: defaults))
        case .bannerVisible(let visible):
            bannerVisible = visible
            if visible { bannerWasShown = true }
        case .stillTrying(let shown):
            stillTrying = shown
        case .title, .stuck:
            break
        }
    }

    // MARK: Look

    func applyAppearance(_ style: UIUserInterfaceStyle) {
        palette = TerminalTheme.palette(for: style)
        applyPalette()
    }

    private func applyPalette() {
        TerminalTheme.apply(palette, to: terminalView)
        container.backgroundColor = terminalView.nativeBackgroundColor
        for bar in [terminalView.keyBar, terminalView.laptopKeyBar] {
            bar?.apply(background: terminalView.nativeBackgroundColor, foreground: terminalView.nativeForegroundColor)
        }
        prefersDarkChrome = palette.prefersDarkChrome
    }

    /// Sets the font and puts the emulator back at the host grid at the new cell size. Never claims.
    private func applyFont(_ size: Int) {
        fontSize = size
        terminalView.font = TerminalTheme.font(macFamily: macFont?.family, size: size)
        if let hostGrid { container.applyHostGrid(hostGrid) }
    }

    /// A pinch ended at `fontSize`: store it as this device's size, commit the font, keep the emulator at the Mac's
    /// grid, then claim the grid once with the fit for this screen. The new grid applies when the Mac echoes it.
    /// An unchanged size stores and claims nothing: a two-finger pan also ends a pinch (device finding 1, TERM-05).
    func pinchEnded(fontSize: Int) {
        guard fontSize != self.fontSize else {
            pinchHUD = nil
            return
        }
        TerminalFontSize.setDeviceSize(fontSize, defaults: defaults)
        applyFont(fontSize)
        let viewport = container.viewportSize
        let fit = FitMaths.fit(viewportWidth: viewport.width, viewportHeight: viewport.height, cell: container.cellSize)
        guard claim(fit) else {
            pinchHUD = nil
            return
        }
        let hud = "\(fit.cols) × \(fit.rows)"
        pinchHUD = hud
        Task {
            try? await Task.sleep(for: .seconds(1))
            if pinchHUD == hud { pinchHUD = nil }
        }
    }

    /// Fit to Screen: claims the Mac's grid once with the fit for the visible viewport at the current cell size.
    func fitToScreen() {
        let viewport = container.viewportSize
        claim(FitMaths.fit(viewportWidth: viewport.width, viewportHeight: viewport.height, cell: container.cellSize))
    }

    func requestFind() {
        findRequests += 1
    }

    /// Font Size Larger and Smaller: a local font change stored for this device. Never claims.
    func adjustFontSize(_ delta: Int) {
        TerminalFontSize.setDeviceSize(fontSize + delta, defaults: defaults)
        applyFont(TerminalFontSize.effectiveSize(macSize: macFont?.size, defaults: defaults))
        showFontHUD()
    }

    /// Font Size Reset: back to the Mac's size (or the default). Never claims.
    func resetFontSize() {
        TerminalFontSize.clearDeviceSize(defaults: defaults)
        applyFont(TerminalFontSize.effectiveSize(macSize: macFont?.size, defaults: defaults))
        showFontHUD()
    }

    /// The pinch HUD reused for the menu and Cmd shortcuts: "{n} pt" for 1 s, with no grid line (nothing is claimed).
    private func showFontHUD() {
        let hud = "\(fontSize) pt"
        pinchHUD = hud
        Task {
            try? await Task.sleep(for: .seconds(1))
            if pinchHUD == hud { pinchHUD = nil }
        }
    }

    // MARK: Paste and keyboard

    var canPaste: Bool { !isReadOnly && pasteboard.hasStrings }

    /// The clipboard text through SwiftTerm's paste encoding, then relay.paste.
    func paste() {
        paste(text: pasteboard.string ?? "")
    }

    /// Overflow-menu Paste: `text` comes from the system paste control.
    func paste(text: String) {
        terminalView.paste(text: text)
    }

    func dismissPasteWarning() {
        pasteWarning = false
    }

    func toggleKeyboard() {
        _ = keyboardShown ? terminalView.resignFirstResponder() : terminalView.becomeFirstResponder()
    }

    /// Jump to Bottom: back to live output, and the view follows the cursor again.
    func jumpToBottom() {
        terminalView.scroll(toPosition: 1)
        container.resumeAutoFollow()
        showsJumpToBottom = false
    }

    /// The only place a resize is requested. Returns whether it was queued (only while live and writable: the Mac
    /// ignores a read-only viewer's resize, IN-01).
    @discardableResult
    func claim(_ grid: GridSize) -> Bool {
        guard status == .live, !isReadOnly else { return false }
        outbound.continuation.yield(.claim(grid))
        return true
    }

    /// Terminal output may open only web and mail links (T-02-29).
    static func allowsOpening(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return ["https", "http", "mailto"].contains(scheme)
    }

    // MARK: Activity

    private var acceptsActivity: Bool {
        guard status == .live, let liveSince else { return false }
        return ContinuousClock.now - liveSince >= Self.replayGrace
    }

    /// An OSC 9 payload: a program message, or a progress report that shows a banner only on a state change.
    func handleOSC9(_ payload: [UInt8]) {
        let kind: ActivityKind?
        switch OSC9Payload.classify(payload) {
        case .text(let raw):
            let text = ActivityText.sanitize(raw)
            kind = text.isEmpty ? nil : .message(text)
        case .progress(let state, let percent):
            kind = progressRule.next(state, percent: percent)
        case .ignored:
            kind = nil
        }
        if let kind { activity.post(surface: surface, sessionName: route.sessionName, kind: kind) }
    }

    private func postActivity(_ kind: ActivityKind) {
        guard acceptsActivity else { return }
        activity.post(surface: surface, sessionName: route.sessionName, kind: kind)
    }

    // MARK: TerminalViewDelegate

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard !isReadOnly else { return }
        container.resumeAutoFollow()
        outbound.continuation.yield(.input(Data(data)))
    }

    /// SwiftTerm calls this only for a user's tap on a link.
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        guard let url = URL(string: request.link), Self.allowsOpening(url) else {
            let scheme = URL(string: request.link)?.scheme.map { String($0.prefix(16)) } ?? "none"
            Self.log.info("ignored a terminal link with scheme \(scheme, privacy: .public)")
            return
        }
        UIApplication.shared.open(url)
    }

    /// OSC 52 write: allowed for parity with the Mac's clipboard plugin, made visible by the toast (T-02-31).
    func clipboardCopy(source: TerminalView, content: Data) {
        guard content.count <= Self.clipboardLimit, let text = String(data: content, encoding: .utf8) else { return }
        pasteboard.string = text
        toast = "Copied"
    }

    /// The Mac can never read the phone's pasteboard (T-02-28).
    func clipboardRead(source: TerminalView) -> Data? { nil }

    /// Sends nothing: this viewer follows the host grid and never reports its own size.
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    /// Position 0 also means "no scrollback" (and the alternate screen), so it counts only when there is some.
    func scrolled(source: TerminalView, position: Double) {
        let shows = position < 1 && source.canScroll
        // Called on every frame of a drag: write only on a change so the screen does not re-render each frame.
        if shows != showsJumpToBottom { showsJumpToBottom = shows }
    }
    /// QUICK-04: a banner, never a sound or haptic (CONTEXT D-21, D-22).
    func bell(source: TerminalView) {
        postActivity(.bell)
    }
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
