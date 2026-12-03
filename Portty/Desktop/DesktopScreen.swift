import PorttyKit
import SwiftUI

/// The pushed desktop screen (UI-SPEC U-01): the bundled viewer on a black stage, opening straight into Connecting.
struct DesktopScreen: View {
    let host: MacHost
    let directory: HostDirectory
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    // Made on first appear, not in init: SwiftUI re-runs init whenever the list above refreshes.
    @State private var model: DesktopSessionModel?
    /// Network changes wake the page while the screen is visible.
    @State private var pathMonitor: PathMonitor?
    @State private var warnedWarm = false
    @State private var showingSurfaces = false
    @State private var showingClipboard = false

    /// The one way a desktop connection is built, so the live test runs the screen's own path.
    static func makeModel(host: MacHost, directory: HostDirectory) -> DesktopSessionModel {
        DesktopSessionModel(host: host, backend: directory.backend(for: host))
    }

    private var presentation: DesktopPresentation {
        DesktopPresentation.make(
            status: model?.status ?? .connecting, hasPicture: model?.hasPicture ?? false,
            stillTrying: model?.stillTrying ?? false, backOnline: model?.backOnline ?? false, macName: host.displayName,
            macState: model?.macState, noPicture: model?.noPicture ?? false, slow: model?.slowConnection ?? false,
            heldAtMac: model?.heldAtMac ?? false, viewOnly: model?.mode == .view, locked: model?.isLocked ?? false,
            canUnlock: model?.canUnlock ?? false)
    }

    private var transition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity)
    }

    var body: some View {
        let presentation = presentation
        screen(presentation)
        .onAppear {
            if let model { model.restart() } else { model = Self.makeModel(host: host, directory: directory) }
            let model = model
            pathMonitor = PathMonitor { model?.wake(.network) }
        }
        .onDisappear {
            pathMonitor = nil
            UIApplication.shared.isIdleTimerDisabled = false
            let model = self.model
            Task { await model?.stop() }
        }
        .onChange(of: scenePhase) { _, phase in model?.scene(phase) }
        // The screen stays awake only while it shows a picture (RESEARCH Pitfall 13).
        .onChange(of: model?.hasPicture ?? false) { _, on in
            UIApplication.shared.isIdleTimerDisabled = on
            if on, model?.backOnline != true { announce("Connected") }
        }
        .onChange(of: model?.status.isReconnecting ?? false) { _, reconnecting in
            if reconnecting { announce("Reconnecting") }
        }
        .onChange(of: model?.backOnline ?? false) { _, shown in
            if shown { announce("Back online") }
        }
        .onChange(of: presentation.finalContent?.title) { _, title in
            if let title { announce(title) }
        }
        .task(id: model?.backOnline) {
            guard model?.backOnline == true else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { model?.backOnline = false }
        }
        .task(id: model?.reconnectingSince) {
            guard let since = model?.reconnectingSince else { return }
            try? await Task.sleep(until: since + .seconds(20), clock: .continuous)
            if !Task.isCancelled, model?.reconnectingSince == since { model?.stillTrying = true }
        }
        .task(id: model?.zoomHUD?.id) {
            guard let hud = model?.zoomHUD else { return }
            try? await Task.sleep(for: .seconds(DesktopSessionModel.zoomHUDSeconds))
            if !Task.isCancelled { model?.clearZoomHUD(hud.id) }
        }
        .task(id: model?.toast?.id) {
            // A progress toast (infinite) stays until the transfer's outcome replaces it.
            guard let toast = model?.toast, toast.seconds.isFinite else { return }
            try? await Task.sleep(for: .seconds(toast.seconds))
            if !Task.isCancelled { model?.clearToast(toast.id) }
        }
        .task {
            checkThermal()
            for await _ in NotificationCenter.default.notifications(named: ProcessInfo.thermalStateDidChangeNotification) {
                checkThermal()
            }
        }
    }

    /// The stage, its overlays and the toolbar (split from body so the type checker keeps up).
    private func screen(_ presentation: DesktopPresentation) -> some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let model {
                // The soft keyboard's hidden responder, behind the stage and never hit. The stage keeps the safe area,
                // so the keyboard and key row shrink it and the page re-fits the video (the Mac's resolution never changes).
                DesktopKeyInputHost(model: model).frame(width: 1, height: 1).allowsHitTesting(false).accessibilityHidden(true)
                ViewerWebView(model: model)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(host.displayName) desktop")
                    .accessibilityValue(presentation.statusWord)
                    .accessibilityIdentifier("desktop.stage")
                    .accessibilityAddTraits(.allowsDirectInteraction)
                    .accessibilityHidden(presentation.finalContent != nil)
            }
            if presentation.showsConnectingCard {
                ConnectingCard(text: presentation.connectingText)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
            }
            if let card = presentation.stageCard {
                // A frozen last frame is dimmed under the card (UI-SPEC colour rules).
                if model?.hasPicture == true { Color.black.opacity(0.5).ignoresSafeArea() }
                DesktopStageCardView(card: card, perform: perform)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
            }
            // Over the stage, not instead of it: the web view stays so Try Again can resume the page.
            if let final = presentation.finalContent {
                DesktopFinalView(content: final, perform: perform)
            }
        }
        // Hides the unlock sheet and the Mac's screen from the app-switcher snapshot (D-22).
        .background(DesktopPrivacyCover(
            shown: DesktopPrivacyCover.shows(unlockSheet: model?.showingUnlock ?? false, phase: scenePhase)))
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                if let hud = model?.zoomHUD {
                    DesktopZoomHUDView(text: hud.text).transition(.opacity)
                }
                if let banner = presentation.banner {
                    DesktopBanner(banner: banner).transition(transition)
                }
                ForEach(presentation.notices, id: \.self) { notice in
                    DesktopNoticeBanner(notice: notice) { model?.dismissSlow() }.transition(transition)
                }
            }
            .padding(.top, 8)
            .padding(.horizontal, 16)
        }
        .overlay(alignment: .bottom) {
            // The lock card sits 24 pt above the safe area, which the keyboard and key row raise; a toast goes above it.
            VStack(spacing: 8) {
                if let toast = model?.toast {
                    TerminalToast(text: toast.text).transition(.opacity)
                }
                if let lock = presentation.lockCard {
                    DesktopLockCard(card: lock) { model?.showingUnlock = true }.transition(.opacity)
                }
            }
            .padding(.bottom, presentation.lockCard == nil ? 16 : 24)
        }
        .animation(.easeOut(duration: 0.2), value: presentation)
        .animation(.easeOut(duration: 0.2), value: model?.toast)
        .animation(.easeOut(duration: 0.2), value: model?.zoomHUD == nil)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(host.displayName).font(.headline).lineLimit(1)
                    HStack(spacing: 4) {
                        StatusDot(role: presentation.dotRole)
                        Text("Desktop · \(presentation.statusWord)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .accessibilityIdentifier("desktop.status")
                    }
                }
            }
            if let model {
                DesktopToolbar(
                    model: model, compact: sizeClass != .regular, showingSurfaces: $showingSurfaces,
                    showingClipboard: $showingClipboard)
            }
        }
        .alert(DesktopSessionModel.lockAlert.title, isPresented: lockBinding) {
            Button(DesktopSessionModel.lockAlert.confirm) { model?.confirmLock() }
            Button(DesktopSessionModel.lockAlert.cancel, role: .cancel) {}
        } message: {
            Text(DesktopSessionModel.lockAlert.message)
        }
        .sheet(isPresented: unlockBinding) {
            if let model { DesktopUnlockSheet(model: model) }
        }
        // Only real lock edges speak; Try Again or a background clearing isLocked says nothing (IN-06).
        .onChange(of: model?.lockAnnouncement?.id) {
            if let text = model?.lockAnnouncement?.text { announce(text) }
        }
    }

    /// The Lock This Mac alert; Don't Lock only closes it.
    private var lockBinding: Binding<Bool> {
        Binding(get: { model?.confirmingLock ?? false }, set: { model?.confirmingLock = $0 })
    }

    /// The Unlock This Mac sheet; a swipe down or Don't Unlock only closes it.
    private var unlockBinding: Binding<Bool> {
        Binding(get: { model?.showingUnlock ?? false }, set: { model?.showingUnlock = $0 })
    }

    private func perform(_ action: DesktopPresentation.Action) {
        switch action {
        case .tryAgain: model?.tryAgain()
        case .backToMacs: dismiss()
        // The app's own Settings page: iOS offers no link to the Local Network pane.
        case .openSettings: UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
        }
    }

    /// Once per visit (RESEARCH Pitfall 13).
    private func checkThermal() {
        guard !warnedWarm, let model else { return }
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
