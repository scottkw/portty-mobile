import PorttyKit
import SwiftUI

/// The desktop screen (UI-SPEC U-01): the bundled viewer on a black stage, opening straight into Connecting.
struct DesktopScreen: View {
    /// From the window's WorkspaceModel, which owns the connection, its web view, scene phase and network wakes: this
    /// screen never starts or stops them, so a container swap or rotation keeps the page live (RESEARCH Pitfall 3).
    let model: DesktopSessionModel
    let web: ViewerWebHost
    @Environment(WorkspaceModel.self) private var workspace
    #if GUEST_LINKS
    @Environment(GuestLinks.self) private var guestLinks: GuestLinks?
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(DuoPostureModel.self) private var posture: DuoPostureModel?
    @State private var warnedWarm = false
    @State private var showingSurfaces = false
    @State private var showingClipboard = false
    /// The screen's own width: the detail column beside the sidebar is narrower than the size class says.
    @State private var width: CGFloat = 0
    /// Laptop mode: the stage's and the key row's tops in window space, so a keyboard that carries the key row above
    /// the fold band shrinks the stage to end above it (D-15).
    @State private var stageTop: CGFloat = 0
    @State private var keyRowTop: CGFloat = 0

    /// Below this the regular toolbar crowds the title line (and desktop.status) out of the bar, for example iPad portrait
    /// beside the sidebar or a narrow Stage Manager window; the compact toolbar keeps every item in Desktop Options.
    static let regularToolbarMinWidth: CGFloat = 700

    private var host: MacHost { model.host }

    private var presentation: DesktopPresentation {
        // A guest's View Only follows its latest rights, and its lease banners (only with control) replace Someone is
        // using this Mac.
        return DesktopPresentation.make(
            status: model.status, hasPicture: model.hasPicture,
            stillTrying: model.stillTrying, backOnline: model.backOnline, macName: host.displayName,
            macState: model.macState, noPicture: model.noPicture, slow: model.slowConnection,
            heldAtMac: !model.isGuest && model.heldAtMac, viewOnly: viewOnly,
            locked: model.isLocked, canUnlock: model.canUnlock, lease: model.leaseShown,
            guestEnded: model.guestEnded != nil)
    }

    /// View Only for both kinds of desktop: a guest's follows its latest rights.
    private var viewOnly: Bool { model.isGuest ? model.rights?.control != true : model.mode == .view }

    /// Laptop mode's lower region, from the same View Only and the states that show a card, banner or guest screen.
    private func lowerContent(_ presentation: DesktopPresentation) -> LaptopDesktopChrome.LowerContent {
        let over = guestWaiting || model.guestEnded != nil
        let live = model.status == .live && model.hasPicture && presentation.stageCard == nil
            && presentation.finalContent == nil && !over
        // Before the hello every desktop reads as View Only (no control right yet): no message until rights arrive.
        let limited = viewOnly && model.rights != nil && !over
        return LaptopDesktopChrome.lowerContent(
            viewOnly: limited && !model.isGuest, guestWithoutControl: limited && model.isGuest, live: live)
    }

    private var transition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity)
    }

    var body: some View {
        let presentation = presentation
        screen(presentation)
        // The screen stays awake only while it shows a picture (RESEARCH Pitfall 13); a swapped-in container sets it again.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = model.hasPicture }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: model.hasPicture) { _, on in
            UIApplication.shared.isIdleTimerDisabled = on
            if on, !model.backOnline { announce("Connected") }
        }
        .onChange(of: model.status.isReconnecting) { _, reconnecting in
            if reconnecting { announce("Reconnecting") }
        }
        .onChange(of: model.captureKeyboard) { _, on in
            announce(on ? "Keyboard captured. Press Control, Option, Command and Return to release." : "Keyboard released.")
        }
        // The Desktop menu's Capture and Release Keyboard, and the suspension of every other command (WorkspaceCommands).
        .focusedSceneValue(model)
        .onChange(of: guestWaiting) { _, waiting in
            #if GUEST_LINKS
            if waiting { announce(GuestCopy.waiting) }
            #endif
        }
        // The model records one ending per connection, so its title is spoken once.
        .onChange(of: model.guestEnded) { _, end in
            #if GUEST_LINKS
            if let end { announce(GuestEndCopy(end, mac: host.displayName).title) }
            #endif
        }
        // A guest hears You're in and each rights change (UI-SPEC status announcements).
        .onChange(of: model.toast?.id) {
            if model.isGuest, let text = model.toast?.text { announce(text) }
        }
        .onChange(of: model.backOnline) { _, shown in
            if shown { announce("Back online") }
        }
        .onChange(of: presentation.finalContent?.title) { _, title in
            if let title { announce(title) }
        }
        .task(id: model.backOnline) {
            guard model.backOnline else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { model.backOnline = false }
        }
        .task(id: model.reconnectingSince) {
            guard let since = model.reconnectingSince else { return }
            try? await Task.sleep(until: since + .seconds(20), clock: .continuous)
            if !Task.isCancelled, model.reconnectingSince == since { model.stillTrying = true }
        }
        .task(id: model.zoomHUD?.id) {
            guard let hud = model.zoomHUD else { return }
            try? await Task.sleep(for: .seconds(DesktopSessionModel.zoomHUDSeconds))
            if !Task.isCancelled { model.clearZoomHUD(hud.id) }
        }
        .task(id: model.toast?.id) {
            // A progress toast (infinite) stays until the transfer's outcome replaces it.
            guard let toast = model.toast, toast.seconds.isFinite else { return }
            try? await Task.sleep(for: .seconds(toast.seconds))
            if !Task.isCancelled { model.clearToast(toast.id) }
        }
        .task {
            checkThermal()
            for await _ in NotificationCenter.default.notifications(named: ProcessInfo.thermalStateDidChangeNotification) {
                checkThermal()
            }
        }
    }

    /// The confined stage plus the toolbar, alert and sheets (split from body so the type checker keeps up).
    private func screen(_ presentation: DesktopPresentation) -> some View {
        let title = SurfaceTitle.desktop(mac: host.displayName, statusLine: statusLine(presentation))
        let lowerContent = lowerContent(presentation)
        // The workspace-owned web view is only re-framed, so a pose change never reconnects; the page re-fits (A-5).
        // In laptop mode it spans the stage, the fold band and the pad (D-14).
        return DuoSurfaceLayout(
            surface: .desktop, background: .black, contentFrame: { Self.laptopLayout($0)?.frame ?? $0.content }
        ) { arrangement in
            stage(presentation, laptop: Self.laptopLayout(arrangement)?
                .fitting(keyRowTop: model.keyboardUp ? keyRowTop - stageTop : nil), lower: lowerContent)
        } lower: { arrangement in
            // The key row strip at the bottom of the lower region (it rides on the keyboard), or the message in place of
            // the pad and key row.
            if Self.laptopLayout(arrangement) != nil, let region = arrangement.lower {
                LaptopDesktopLower(input: web.keyInput, content: lowerContent, messageHeight: region.height - Self.padInset)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { keyRowTop = $0 }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        // Vertical bars draw these and drop the principal; tests then read the status from desktop.stage's value.
        .navigationTitle(title.title)
        .navigationSubtitle(SurfaceTitle.systemSubtitle(
            title.subtitle, verticalBars: posture?.reading.verticalBars ?? false))
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            if SurfaceTitle.usesPrincipal(verticalBars: posture?.reading.verticalBars ?? false) {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text(title.title).font(.headline).lineLimit(1)
                        HStack(spacing: 4) {
                            StatusDot(role: presentation.dotRole)
                            Text(title.subtitle)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .accessibilityIdentifier("desktop.status")
                        }
                    }
                }
            }
            DesktopToolbar(
                model: model, compact: sizeClass != .regular || width < Self.regularToolbarMinWidth,
                laptop: posture?.surfaceMode == .laptop,
                showingSurfaces: $showingSurfaces, showingClipboard: $showingClipboard)
        }
        .alert(DesktopSessionModel.lockAlert.title, isPresented: lockBinding) {
            Button(DesktopSessionModel.lockAlert.confirm) { model.confirmLock() }
            Button(DesktopSessionModel.lockAlert.cancel, role: .cancel) {}
        } message: {
            Text(DesktopSessionModel.lockAlert.message)
        }
        .sheet(isPresented: unlockBinding) {
            DesktopUnlockSheet(model: model)
        }
        // Only real lock edges speak; Try Again or a background clearing isLocked says nothing (IN-06).
        .onChange(of: model.lockAnnouncement?.id) {
            if let text = model.lockAnnouncement?.text { announce(text) }
        }
    }

    /// The stage and its overlays, laid out in the surface's fold-free rect. In laptop mode the web view also spans the
    /// fold band and the pad, and the cards and toasts stay in the stage region above the fold.
    private func stage(
        _ presentation: DesktopPresentation, laptop: DesktopLaptopLayout?, lower: LaptopDesktopChrome.LowerContent
    ) -> some View {
        let belowStage = laptop.map { $0.frame.height - $0.stage.maxY } ?? 0
        let belowFoldTop = laptop.map { $0.frame.height - $0.fold.minY } ?? 0
        return ZStack {
            Color.black.ignoresSafeArea()
            // The soft keyboard's hidden responder, behind the stage and never hit. The stage keeps the safe area,
            // so the keyboard and key row shrink it and the page re-fits the video (the Mac's resolution never changes).
            DesktopKeyInputHost(web: web).frame(width: 1, height: 1).allowsHitTesting(false).accessibilityHidden(true)
            ViewerWebView(web: web)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(host.displayName) desktop")
                .accessibilityValue(presentation.statusWord)
                .accessibilityHint(stageHint)
                .accessibilityIdentifier("desktop.stage")
                .accessibilityAddTraits(.allowsDirectInteraction)
                .accessibilityHidden(presentation.finalContent != nil || model.guestEnded != nil)
            if let laptop, case .padAndKeyRow(let enabled) = lower {
                // The page draws the pad and hides it from accessibility; this is its one VoiceOver element. Touches
                // pass through to the web view.
                Color.clear
                    .frame(width: laptop.pad.width, height: laptop.pad.height)
                    .position(x: laptop.pad.midX, y: laptop.pad.midY)
                    .accessibilityElement()
                    .accessibilityLabel("Trackpad")
                    .accessibilityHint("Turn off VoiceOver to control the Mac with touch.")
                    .accessibilityIdentifier("laptop.pad")
                    .disabled(!enabled)
                    .allowsHitTesting(false)
                if !enabled {
                    // Not live: the pad dims and swallows touches (the page's gate drops input while not streaming too).
                    Color.black.opacity(0.5)
                        .frame(width: laptop.pad.width, height: laptop.pad.height)
                        .contentShape(Rectangle())
                        .onTapGesture {}
                        .position(x: laptop.pad.midX, y: laptop.pad.midY)
                        .accessibilityHidden(true)
                }
            }
            // Cards cover the stage region only (in laptop mode the pad stays below them).
            ZStack {
                if presentation.showsConnectingCard {
                    connectingCard(presentation)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
                }
                if let card = presentation.stageCard {
                    // A frozen last frame is dimmed under the card (UI-SPEC colour rules).
                    if model.hasPicture { Color.black.opacity(0.5).ignoresSafeArea() }
                    DesktopStageCardView(card: card, perform: perform)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
                }
                // Over the stage, not instead of it: the web view stays so Try Again can resume the page.
                if let final = presentation.finalContent {
                    DesktopFinalView(content: final, perform: perform)
                }
                #if GUEST_LINKS
                // Every guest ending: one exact final state, never retried on its own (GUEST-03).
                if let end = model.guestEnded {
                    GuestFinalView(
                        copy: GuestEndCopy(end, mac: host.displayName), holdTryAgain: GuestEndCopy.holdsTryAgain(end),
                        perform: guestAction)
                }
                #endif
            }
            .padding(.bottom, belowStage)
            #if DEBUG
            if model.dryInput {
                // UI rows check this exists (dry input is on) before they touch the stage, then read the frames kept back.
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityLabel("Input probe")
                    .accessibilityValue(model.inputProbes.joined(separator: " "))
                    .accessibilityIdentifier("desktop.inputProbe")
                    .allowsHitTesting(false)
                // The zoom HUD lives 1 s, too short to poll: rows read how many zoom events (HUD shows) there were.
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityLabel("Zoom events")
                    .accessibilityValue("\(model.zoomCount)")
                    .accessibilityIdentifier("desktop.zoomEvents")
                    .allowsHitTesting(false)
            }
            #endif
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { stageTop = $0 }
        // Hides the unlock sheet and the Mac's screen from the app-switcher snapshot (D-22).
        .background(DesktopPrivacyCover(
            shown: DesktopPrivacyCover.shows(unlockSheet: model.showingUnlock, phase: scenePhase)))
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                // First, never hidden by Reconnecting and not one of the two banners (UI-SPEC Overlay stacking).
                if model.captureKeyboard { KeyCapturePill(model: model).transition(transition) }
                if let hud = model.zoomHUD {
                    DesktopZoomHUDView(text: hud.text).transition(.opacity)
                }
                if let banner = presentation.banner {
                    DesktopBanner(banner: banner).transition(transition)
                }
                ForEach(presentation.notices, id: \.self) { notice in
                    DesktopNoticeBanner(notice: notice) { model.dismissSlow() }.transition(transition)
                }
                // Activity from any connected session goes last (UI-SPEC Overlay stacking, CONTEXT D-21).
                if presentation.showsActivityBanner { ActivityBanner() }
            }
            .padding(.top, 8)
            .padding(.horizontal, 16)
        }
        .overlay(alignment: .bottom) {
            // The lock card sits 24 pt above the safe area, which the keyboard and key row raise; a toast goes above it.
            VStack(spacing: 8) {
                if let toast = model.toast {
                    TerminalToast(text: toast.text).transition(.opacity)
                }
                if let lock = presentation.lockCard {
                    DesktopLockCard(card: lock, atMacText: lockText) { model.showingUnlock = true }.transition(.opacity)
                }
            }
            // Laptop mode: in the stage region, the same distance above the fold band.
            .padding(.bottom, (presentation.lockCard == nil ? 16 : 24) + belowFoldTop)
        }
        // The page gets the stage, pad and fold rects after every change, and off when laptop mode ends.
        .onChange(of: laptop, initial: true) { _, layout in model.setLaptopLayout(layout) }
        .animation(.easeOut(duration: 0.2), value: presentation)
        .animation(.easeOut(duration: 0.2), value: model.toast)
        .animation(.easeOut(duration: 0.2), value: model.zoomHUD == nil)
        .animation(.easeOut(duration: 0.2), value: model.captureKeyboard)
    }

    /// A guest still at the Mac's Admit prompt sees the Waiting card instead (a silent re-admission never waits).
    @ViewBuilder private func connectingCard(_ presentation: DesktopPresentation) -> some View {
        #if GUEST_LINKS
        if guestWaiting {
            // Cancel ends the guest through the window's teardown; the link stays saved.
            GuestWaitingCard(mac: host.displayName) { workspace.closeGuest() }
        } else {
            ConnectingCard(text: presentation.connectingText)
        }
        #else
        ConnectingCard(text: presentation.connectingText)
        #endif
    }

    /// Line 2 of the principal title.
    private func statusLine(_ presentation: DesktopPresentation) -> String {
        #if GUEST_LINKS
        if model.isGuest {
            return GuestCopy.statusLine(word: presentation.statusWord, waiting: guestWaiting, end: model.guestEnded)
        }
        #endif
        return "Desktop · \(presentation.statusWord)"
    }

    private var guestWaiting: Bool { model.guestAdmission == .waiting && model.guestEnded == nil }

    /// The lock card's text-only words: a guest asks the person at the Mac (it never gets the Unlock button).
    private var lockText: String {
        #if GUEST_LINKS
        if model.isGuest { return GuestCopy.lockCard }
        #endif
        return DesktopLockCard.atMacDefault
    }

    /// The stage's VoiceOver hint: a guest without control hears who can allow it.
    private var stageHint: String {
        #if GUEST_LINKS
        if model.isGuest, model.rights?.control != true { return GuestCopy.viewOnlyHint }
        #endif
        return ""
    }

    /// The Lock This Mac alert; Don't Lock only closes it.
    private var lockBinding: Binding<Bool> {
        Binding(get: { model.confirmingLock }, set: { model.confirmingLock = $0 })
    }

    /// The Unlock This Mac sheet; a swipe down or Don't Unlock only closes it.
    private var unlockBinding: Binding<Bool> {
        Binding(get: { model.showingUnlock }, set: { model.showingUnlock = $0 })
    }

    private func perform(_ action: DesktopPresentation.Action) {
        switch action {
        case .tryAgain: model.tryAgain()
        // The placeholder at regular width, the list at compact width; the window stops and tears the desktop down.
        case .backToMacs: workspace.clearSurface()
        // The app's own Settings page: iOS offers no link to the Local Network pane.
        case .openSettings: UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
        }
    }

    #if GUEST_LINKS
    /// A guest final state's buttons. Close and Delete Link end the guest through the window's teardown; the rest start
    /// one new connection (the model ignores a second tap until the next ending). No link is deleted on its own.
    private func guestAction(_ button: GuestEndCopy.Button) {
        switch button {
        case .close: workspace.closeGuest()
        case .askAgain, .watchHere, .tryAgain, .reconnect: model.tryAgain()
        case .deleteLink:
            let failed = { model.showToast(GuestCopy.removeFailed, seconds: 4) }
            guard case .guest(let link) = model.desktopMode, let guestLinks else { return failed() }
            do {
                try guestLinks.delete(link: link)
                workspace.closeGuest()
            } catch {
                // The final state stays so the user can try again.
                failed()
            }
        case .getTailscale: break // a Link: the system opens the App Store
        }
    }
    #endif

    /// Once per visit (RESEARCH Pitfall 13).
    private func checkThermal() {
        guard !warnedWarm else { return }
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical:
            warnedWarm = true
            model.showToast("This device is getting warm. The picture may slow down.", seconds: 5)
        default:
            break
        }
    }

    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
}

/// Laptop mode's desktop geometry (CONTEXT D-12, D-14, UI-SPEC U-05). `frame` is the web view's rect in the container;
/// the rest are in web-view points (CSS pixels in the page).
struct DesktopLaptopLayout: Equatable {
    var frame: CGRect
    var stage: CGRect
    var pad: CGRect
    var fold: CGRect

    /// The laptopLayout command's JSON (sanitised arrangement numbers, so always finite). Each rect is clipped to the
    /// web view, as the page requires: a fold may start up to a point outside the window.
    var json: String {
        func rect(_ raw: CGRect) -> String {
            let clipped = raw.intersection(CGRect(origin: .zero, size: frame.size))
            let r = clipped.isNull ? .zero : clipped
            return #"{"x":\#(Double(r.minX)),"y":\#(Double(r.minY)),"w":\#(Double(r.width)),"h":\#(Double(r.height))}"#
        }
        return #"{"on":true,"stage":\#(rect(stage)),"pad":\#(rect(pad)),"fold":\#(rect(fold))}"#
    }

    /// The stage once the key row rides on a keyboard whose top is above the fold band's bottom (keyboard taller than
    /// the lower region): it ends 8 points above the key row, so nothing is hidden under it (D-15). `keyRowTop` is in
    /// web-view points; nil while the keyboard is hidden.
    func fitting(keyRowTop: CGFloat?) -> DesktopLaptopLayout {
        guard let keyRowTop, keyRowTop + DesktopKeyRow.height < fold.maxY else { return self }
        var fitted = self
        fitted.stage.size.height = max(0, min(stage.height, keyRowTop - DesktopScreen.padInset - stage.minY))
        return fitted
    }
}

extension DesktopScreen {
    /// The key row strip at the bottom of the lower region (52 points of key row, plan 06-07, plus an 8-point gap).
    static let keyRowStrip: CGFloat = 60
    /// The pad's inset from the lower region's sides and top.
    static let padInset: CGFloat = 8

    /// nil outside laptop mode. The web view runs from the stage's top to the key row strip, and the pad fills the lower
    /// region inset 8 points from its sides and from the fold side, down to the strip (whose top 8 points are the gap).
    static func laptopLayout(_ arrangement: DuoArrangement) -> DesktopLaptopLayout? {
        guard arrangement.mode == .laptop, let fold = arrangement.fold, let lower = arrangement.lower else { return nil }
        let content = arrangement.content
        let bottom = lower.maxY - keyRowStrip
        let frame = CGRect(
            x: content.minX, y: content.minY, width: content.width, height: max(content.height, bottom - content.minY))
        let local = { (r: CGRect) in r.offsetBy(dx: -frame.minX, dy: -frame.minY) }
        let pad = CGRect(
            x: lower.minX + padInset, y: lower.minY + padInset,
            width: max(0, lower.width - 2 * padInset), height: max(0, bottom - lower.minY - padInset))
        return DesktopLaptopLayout(frame: frame, stage: local(content), pad: local(pad), fold: local(fold))
    }
}
