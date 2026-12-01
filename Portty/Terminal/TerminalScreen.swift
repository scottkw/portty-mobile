import PorttyKit
import SwiftUI
import UIKit

private struct TerminalHost: UIViewRepresentable {
    let model: TerminalSessionModel

    func makeUIView(context: Context) -> GridScrollContainer {
        let terminal = model.terminalView
        DispatchQueue.main.async { _ = terminal.becomeFirstResponder() }
        return model.container
    }

    func updateUIView(_ container: GridScrollContainer, context: Context) {}
}

struct TerminalScreen: View {
    let route: SessionRoute
    let directory: HostDirectory
    @Environment(TerminalSessionStore.self) private var store
    // Taken from the store on first appear, not in init: SwiftUI re-runs init whenever the list above refreshes. The
    // store keeps the model (and its last screen) after this screen goes away.
    @State private var model: TerminalSessionModel?

    var body: some View {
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
                    Text("\(route.macName) · \(statusText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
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

    private var statusText: String {
        switch model?.status ?? .connecting {
        case .connecting: "Connecting..."
        case .live: "Live"
        case .reconnecting: "Reconnecting..."
        case .final: "Ended"
        }
    }

    private func content(_ model: TerminalSessionModel) -> some View {
        TerminalHost(model: model)
            .background(Color(uiColor: model.terminalView.nativeBackgroundColor).ignoresSafeArea())
            .overlay {
                if let hud = model.pinchHUD {
                    Text(hud)
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .glassEffect(.regular, in: Capsule())
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.2), value: model.pinchHUD)
            .overlay {
                if model.status == .connecting, model.hostGrid == nil {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Connecting to \(route.sessionName)...").foregroundStyle(.secondary)
                    }
                }
            }
    }
}
