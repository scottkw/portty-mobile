import PorttyKit
import SwiftUI
import UIKit

private struct TerminalHost: UIViewRepresentable {
    let model: TerminalSessionModel

    func makeUIView(context: Context) -> GridScrollContainer {
        let terminal = model.terminalView
        if !model.isReadOnly, model.presentation.finalContent == nil {
            DispatchQueue.main.async { _ = terminal.becomeFirstResponder() }
        }
        return model.container
    }

    func updateUIView(_ container: GridScrollContainer, context: Context) {}
}

struct TerminalScreen: View {
    let route: SessionRoute
    let directory: HostDirectory
    @Environment(TerminalSessionStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Taken from the store on first appear, not in init: SwiftUI re-runs init whenever the list above refreshes. The
    // store keeps the model (and its last screen) after this screen goes away.
    @State private var model: TerminalSessionModel?
    /// Non-nil while the find bar is open.
    @State private var find: FindController?

    var body: some View {
        let presentation = model?.presentation
        Group {
            if let model {
                content(model)
            } else {
                Color.clear
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(route.sessionName).font(.headline).lineLimit(1)
                    HStack(spacing: 4) {
                        StatusDot(role: presentation?.dotRole ?? .neutral)
                        Text("\(route.macName) · \(presentation?.statusWord ?? "Connecting...")")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let model { trailingControls(model) }
            }
        }
        .toolbarColorScheme(model?.prefersDarkChrome == true ? .dark : .light, for: .navigationBar)
        .task {
            let model = self.model ?? store.model(for: route, makeBackend: { directory.backend(for: route.host) })
            self.model = model
            await model.run()
        }
        .onDisappear {
            let model = self.model
            Task { await model?.stop() }
        }
    }

    /// Trailing toolbar in UI-SPEC order: Find, soft-keyboard toggle (not in read-only), overflow menu.
    @ViewBuilder
    private func trailingControls(_ model: TerminalSessionModel) -> some View {
        Button {
            if find == nil { find = FindController(terminalView: model.terminalView) } else { closeFind() }
        } label: {
            Image(systemName: "magnifyingglass")
        }
        .keyboardShortcut("f", modifiers: .command)
        .accessibilityLabel("Find in Scrollback")
        .help("Find in Scrollback")
        if !model.isReadOnly {
            let label = model.keyboardShown ? "Hide Keyboard" : "Show Keyboard"
            Button {
                model.toggleKeyboard()
            } label: {
                Image(systemName: model.keyboardShown ? "keyboard.chevron.compact.down" : "keyboard")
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
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Terminal Options")
        .help("Terminal Options")
    }

    private func closeFind() {
        find?.close()
        find = nil
    }

    private var transition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity)
    }

    private func content(_ model: TerminalSessionModel) -> some View {
        let presentation = model.presentation
        return ZStack {
            TerminalHost(model: model)
                .background(Color(uiColor: model.terminalView.nativeBackgroundColor).ignoresSafeArea())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(route.sessionName) terminal")
                .accessibilityAddTraits(.allowsDirectInteraction)
                .accessibilityHidden(presentation.finalContent != nil)
            if let final = presentation.finalContent {
                FinalStateView(content: final) { perform($0, model) }
            }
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
            }
            .padding(.top, 8)
            .padding(.horizontal, 16)
            .transition(transition)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let find {
                FindBar(
                    find: find,
                    background: Color(uiColor: model.terminalView.keyBar?.backgroundColor ?? .secondarySystemBackground),
                    close: closeFind)
            }
        }
        .overlay {
            if let hud = model.pinchHUD {
                TerminalToast(text: hud).transition(.opacity)
            }
        }
        .overlay {
            if presentation.showsConnectingOverlay {
                VStack(spacing: 12) {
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
                .padding(.bottom, 8)
                .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                TerminalToast(text: toast).padding(.bottom, 16).transition(.opacity)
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
        case .backToMacs: dismiss()
        case .showLastScreen: model.showsLastScreen = true
        case .reconnectSession: model.reconnect()
        }
    }

    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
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
            VStack(alignment: .leading, spacing: 2) {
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
