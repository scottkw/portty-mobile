import Observation
import PorttyKit
import SwiftUI

/// Demo Mode (STORE-03, CONTEXT D-06): while on, every window shows `HostDirectory.demo()` instead of the real list.
/// App-wide and never persisted, so every launch starts with it off. Each window keeps its own session store (Phase 4
/// D-02), so the demo needs no store of its own: the windows' demo stores are stopped on exit.
@MainActor @Observable
final class DemoMode {
    private(set) var directory: HostDirectory?

    var isOn: Bool { directory != nil }

    func enter() {
        guard directory == nil else { return }
        directory = .demo()
        AccessibilityNotification.Announcement("Demo Mode on").post()
    }

    /// Stops every demo session in every window, then the windows rebuild on the real directory, which Demo Mode never
    /// touched.
    func exit() {
        guard let directory else { return }
        for window in SceneRegistry.shared.all where window.directory === directory {
            window.clearSurface()
            window.store.stopAll()
        }
        self.directory = nil
        AccessibilityNotification.Announcement("Demo Mode off").post()
    }
}

/// The first section of the demo host list (UI-SPEC Demo Mode): not dismissable.
struct DemoModeBanner: View {
    var body: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Demo Mode").font(.headline)
                    Text("These are sample Macs built into Portty. Nothing here connects to a real Mac or the internet.")
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "play.rectangle.on.rectangle")
                    .foregroundStyle(TerminalPresentation.StatusRole.neutral.color)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("demo.banner")
        }
    }
}
