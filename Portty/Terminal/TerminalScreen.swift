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
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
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
            Group {
                if let banner = presentation.banner {
                    if banner.role == .good {
                        BackOnlineBanner()
                    } else {
                        ReconnectBanner(banner: banner)
                    }
                }
            }
            .padding(.top, 8)
            .padding(.horizontal, 16)
            .transition(transition)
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
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                TerminalToast(text: toast).padding(.bottom, 16).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: presentation.banner)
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
