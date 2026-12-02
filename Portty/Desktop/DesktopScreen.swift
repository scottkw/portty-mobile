import PorttyKit
import SwiftUI

/// The pushed desktop screen (UI-SPEC U-01): the bundled viewer on a black stage, opening straight into Connecting.
struct DesktopScreen: View {
    let host: MacHost
    let directory: HostDirectory
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Made on first appear, not in init: SwiftUI re-runs init whenever the list above refreshes.
    @State private var model: DesktopSessionModel?

    /// The one way a desktop connection is built, so the live test runs the screen's own path.
    static func makeModel(host: MacHost, directory: HostDirectory) -> DesktopSessionModel {
        DesktopSessionModel(host: host, backend: directory.backend(for: host))
    }

    private var statusWord: String { model?.hasPicture == true ? "Live" : "Connecting..." }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let model {
                ViewerWebView(model: model)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(host.displayName) desktop")
                    .accessibilityValue(statusWord)
                    .accessibilityIdentifier("desktop.stage")
                    .accessibilityAddTraits(.allowsDirectInteraction)
            }
            if model?.hasPicture != true {
                ConnectingCard(macName: host.displayName)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: model?.hasPicture)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(host.displayName).font(.headline).lineLimit(1)
                    HStack(spacing: 4) {
                        StatusDot(role: model?.hasPicture == true ? .good : .neutral)
                        Text("Desktop · \(statusWord)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .accessibilityIdentifier("desktop.status")
                    }
                }
            }
        }
        .onAppear {
            if model == nil { model = Self.makeModel(host: host, directory: directory) }
        }
        .onDisappear {
            let model = self.model
            Task { await model?.stop() }
        }
    }
}

/// Stage card shown until the first picture (UI-SPEC Stage cards: Connecting).
private struct ConnectingCard: View {
    let macName: String

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Connecting to \(macName)...")
                .font(.headline)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: 400)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }
}
