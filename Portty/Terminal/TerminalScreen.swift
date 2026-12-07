import PorttyKit
import SwiftUI
import UIKit

private struct TerminalHost: UIViewRepresentable {
    let model: TerminalSessionModel

    func makeUIView(context: Context) -> TerminalSlot {
        let terminal = model.terminalView
        // First appearance only (D-17); after that GridScrollContainer keeps whatever focus the user left.
        if !model.hasAutoFocused, !model.isReadOnly, model.presentation.finalContent == nil {
            model.hasAutoFocused = true
            DispatchQueue.main.async { _ = terminal.becomeFirstResponder() }
        }
        return TerminalSlot(container: model.container)
    }

    func updateUIView(_ slot: TerminalSlot, context: Context) {}
}

/// Each terminal screen gets its own slot; the model's one container moves into it only once the slot is on screen.
/// Handing SwiftUI the container itself let it re-parent the container while the previous screen still showed it (a
/// size-class swap, or the same session pushed during a transition): UIKit then resigned the focused terminal inside
/// SwiftUI's update, and the keyboard change re-entered that update and hung the app (debug terminal-resign-hang).
final class TerminalSlot: UIView {
    private let container: UIView

    init(container: UIView) {
        self.container = container
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window, container.superview !== self else { return }
        if container.window == nil || container.window === window {
            adopt()  // No window change, so nothing resigns: a focused terminal keeps its keyboard.
        } else {
            // From another window the move resigns the terminal, so it waits until SwiftUI's update is over.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, container.superview !== self else { return }
                adopt()
            }
        }
    }

    private func adopt() {
        addSubview(container)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if container.superview === self { container.frame = bounds }
    }
}

struct TerminalScreen: View {
    /// From the window's WorkspaceModel, which owns the connection: this screen never starts or stops it, so a
    /// container swap or a pop keeps the session (RESEARCH Pitfall 3).
    let model: TerminalSessionModel
    @Environment(WorkspaceModel.self) private var workspace
    @Environment(DuoPostureModel.self) private var posture: DuoPostureModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Non-nil while the find bar is open.
    @State private var find: FindController?
    /// The terminal had keyboard focus when find opened, so closing find gives it back (Esc, UI-SPEC).
    @State private var refocusAfterFind = false
    /// Laptop mode: where the riding stack ends (the keyboard's top, or the lower region's bottom) and whether 52 points
    /// remain for the controls row between the fold band and the key bar (UI-SPEC U-04 collapse rule).
    @State private var lowerFit = LowerFit(stackBottom: .infinity, rowFits: true)

    private struct LowerFit: Equatable {
        var stackBottom: CGFloat
        var rowFits: Bool
    }

    private var route: SessionRoute { model.route }

    var body: some View {
        let presentation = model.presentation
        let title = SurfaceTitle.terminal(session: route.sessionName, mac: route.macName, status: presentation.statusWord)
        let background = Color(uiColor: model.terminalView.nativeBackgroundColor)
        // Plan 06-05: in laptop mode the trailing controls live in the lower region's row instead of the nav bar.
        let laptop = posture?.surfaceMode == .laptop
        let rowShown = laptop && lowerFit.rowFits
        let keyBarHeight = model.isReadOnly ? 0 : KeyBar.height
        // The stack riding on the keyboard: key bar, controls row while shown, find bar while open (52 points each).
        let stackHeight = laptop
            ? keyBarHeight + (rowShown ? KeyBar.height : 0) + (find == nil ? 0 : 52) : 0
        // Banners, toasts, Jump to Bottom and the find bar follow the confined content (D-04).
        DuoSurfaceLayout(surface: .terminal, background: background) { arrangement in
            // A keyboard above the fold carries the stack into the content: toasts and Jump to Bottom move above it.
            content(model, laptop: laptop,
                    lift: laptop ? max(0, arrangement.content.maxY - (lowerFit.stackBottom - stackHeight)) : 0)
        } lower: { arrangement in
            if laptop, arrangement.mode == .laptop, let region = arrangement.lower {
                LaptopTerminalLower(
                    terminal: model.terminalView, showsKeyBar: !model.isReadOnly, showsRow: rowShown, background: background
                ) {
                    if let find { findBar(find) }
                } controls: {
                    trailingControls(model, inRow: true)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                // The frame ends at the keyboard's top (or the lower region's bottom), in the container's space.
                .onGeometryChange(for: LowerFit.self) { proxy in
                    let bottom = proxy.size.height
                    return LowerFit(stackBottom: bottom,
                                    rowFits: bottom - keyBarHeight - region.minY >= KeyBar.height)
                } action: { lowerFit = $0 }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        // Vertical bars draw these and drop the principal (RESEARCH Pitfall 3); horizontal bars show the principal.
        .navigationTitle(title.title)
        .navigationSubtitle(SurfaceTitle.systemSubtitle(
            title.subtitle, verticalBars: posture?.reading.verticalBars ?? false))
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
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            // Back in the nav bar outside laptop mode and while the keyboard leaves no room for the row (U-04).
            if !rowShown {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    trailingControls(model, inRow: false)
                }
            }
        }
        .toolbarColorScheme(model.prefersDarkChrome ? .dark : .light, for: .navigationBar)
        // Cmd+F is declared once, in the Terminal menu (WorkspaceCommands).
        .onChange(of: model.findRequests) {
            if find == nil { openFind() }
        }
        .onChange(of: stackHeight, initial: true) { _, height in model.container.reservedAboveKeyboard = height }
    }

    private func findBar(_ find: FindController) -> some View {
        FindBar(
            find: find,
            focusRequest: model.findRequests,
            background: Color(uiColor: model.terminalView.keyBar?.backgroundColor ?? .secondarySystemBackground),
            close: closeFind)
    }

    /// Trailing toolbar in UI-SPEC order: Find, soft-keyboard toggle (not in read-only), overflow menu. Shown either in
    /// the nav bar or in laptop mode's controls row (`inRow`, 44-point targets), never both.
    @ViewBuilder
    private func trailingControls(_ model: TerminalSessionModel, inRow: Bool) -> some View {
        Button {
            if find == nil { openFind() } else { closeFind() }
        } label: {
            Image(systemName: "magnifyingglass").rowTarget(inRow)
        }
        .accessibilityLabel("Find in Scrollback")
        .help("Find in Scrollback")
        if !model.isReadOnly {
            let label = model.keyboardShown ? "Hide Keyboard" : "Show Keyboard"
            Button {
                model.toggleKeyboard()
            } label: {
                Image(systemName: model.keyboardShown ? "keyboard.chevron.compact.down" : "keyboard").rowTarget(inRow)
            }
            .accessibilityLabel(label)
            .help(label)
        }
        Menu {
            // The system paste control: iOS hands it the clipboard with no Allow Paste prompt, where a programmatic
            // read of another app's text came back empty (F1).
            PasteButton(payloadType: String.self) { strings in
                Task { @MainActor in model.paste(text: strings.joined()) }
            }
            .disabled(!model.canPaste)
            Menu("Font Size", systemImage: "textformat.size") {
                Button("Larger") { model.adjustFontSize(1) }
                Button("Smaller") { model.adjustFontSize(-1) }
                Button("Reset") { model.resetFontSize() }
            }
            if !model.isReadOnly {
                Button {
                    model.fitToScreen()
                } label: {
                    Text("Fit to Screen")
                    Text("Resizes the terminal on the Mac")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle").rowTarget(inRow)
        }
        .accessibilityLabel("Terminal Options")
        .help("Terminal Options")
    }

    private func openFind() {
        refocusAfterFind = model.keyboardShown
        find = FindController(terminalView: model.terminalView)
    }

    private func closeFind() {
        find?.close()
        find = nil
        if refocusAfterFind { _ = model.terminalView.becomeFirstResponder() }
    }

    private var transition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity)
    }

    /// `laptop`: the find bar is in the lower region. `lift`: how far the laptop stack reaches into the content.
    private func content(_ model: TerminalSessionModel, laptop: Bool, lift: CGFloat) -> some View {
        let presentation = model.presentation
        return ZStack {
            // No background of its own: DuoSurfaceLayout paints the same colour under every safe area. One here grew
            // through the safe areas into this element's frame, past the fold once the keyboard reached it (C09).
            TerminalHost(model: model)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(route.sessionName) terminal")
                .accessibilityAddTraits(.allowsDirectInteraction)
                .accessibilityHidden(presentation.finalContent != nil)
            if let final = presentation.finalContent {
                FinalStateView(content: final) { perform($0, model) }
            }
            #if DEBUG
            // UI tests read the font size: the 1 s HUD often ends before XCUITest's next snapshot.
            Color.clear.frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel("Font size")
                .accessibilityValue("\(model.fontSize)")
                .accessibilityIdentifier("terminal.fontSize")
            #endif
        }
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                if let banner = presentation.banner {
                    if banner.role == .good {
                        BackOnlineBanner()
                    } else {
                        ReconnectBanner(banner: banner)
                    }
                }
                if model.pasteWarning {
                    PasteWarningBanner { model.dismissPasteWarning() }
                }
                // Below the others; Reconnecting hides it, and at most two banners show (UI-SPEC overlay stacking).
                let reconnecting = presentation.banner.map { $0.role != .good } ?? false
                if !reconnecting, presentation.banner == nil || !model.pasteWarning {
                    ActivityBanner()
                }
            }
            .padding(.top, 8)
            .padding(.horizontal, 16)
            .transition(transition)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let find, !laptop { findBar(find) }
        }
        .overlay {
            if let hud = model.pinchHUD {
                TerminalToast(text: hud).transition(.opacity)
            }
        }
        .overlay {
            if presentation.showsConnectingOverlay {
                VStack(spacing: 8) {
                    ProgressView()
                    Text(presentation.connectingText).foregroundStyle(.secondary)
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if model.showsJumpToBottom {
                Button {
                    model.jumpToBottom()
                } label: {
                    Image(systemName: "chevron.down.circle.fill").font(.title2).frame(width: 44, height: 44)
                }
                .glassEffect(.regular.interactive(), in: Capsule())
                .accessibilityLabel("Jump to Bottom")
                .help("Jump to Bottom")
                .padding(.trailing, 16)
                .padding(.bottom, 8 + lift)
                .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                TerminalToast(text: toast).padding(.bottom, 16 + lift).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: presentation.banner)
        .animation(.easeOut(duration: 0.2), value: model.pasteWarning)
        .animation(.easeOut(duration: 0.2), value: model.showsJumpToBottom)
        .animation(.easeOut(duration: 0.2), value: model.pinchHUD)
        .animation(.easeOut(duration: 0.2), value: model.toast)
        .task(id: model.toast) {
            guard model.toast != nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { model.toast = nil }
        }
        .task(id: model.backOnline) {
            guard model.backOnline else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { model.backOnline = false }
        }
        .onChange(of: model.bannerVisible) { _, visible in
            if visible { announce("Reconnecting") }
        }
        .onChange(of: model.backOnline) { _, shown in
            if shown { announce("Back online") }
        }
        .onChange(of: model.status) { _, status in
            if status == .final(.sessionEnded) { announce("Session ended") }
        }
    }

    private func perform(_ action: TerminalPresentation.Action, _ model: TerminalSessionModel) {
        switch action {
        case .backToMacs: workspace.clearSurface()
        case .showLastScreen: model.showsLastScreen = true
        case .reconnectSession: model.reconnect()
        }
    }

    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
}

private extension View {
    /// Laptop mode's controls row: 44-point targets (UI-SPEC); the nav bar sizes its own items.
    @ViewBuilder
    func rowTarget(_ inRow: Bool) -> some View {
        if inRow { font(.title3).frame(width: 44, height: 44).contentShape(Rectangle()) } else { self }
    }
}

/// Paste cut short: Attention role, stays until dismissed (TERM-07). Same glass as the reconnect banner.
private struct PasteWarningBanner: View {
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(TerminalPresentation.StatusRole.attention.color)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Paste may be incomplete").font(.headline)
                Text("The connection closed while pasting. The Mac may have received only part of the text.")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Button(action: dismiss) {
                Image(systemName: "xmark").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Dismiss")
            .help("Dismiss")
        }
        .padding(.leading, 16)
        .padding(.vertical, 4)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22))
    }
}
