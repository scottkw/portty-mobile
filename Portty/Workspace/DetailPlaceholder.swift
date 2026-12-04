import SwiftUI

/// The detail column with no surface open: a new window, or after Back to Macs at regular width (UI-SPEC copy).
struct DetailPlaceholder: View {
    let hasMacs: Bool

    var body: some View {
        ContentUnavailableView {
            Label {
                Text("Choose a session or desktop").font(.title2.weight(.semibold))
            } icon: {
                Image(systemName: "macwindow").foregroundStyle(.secondary)
            }
        } description: {
            Text(hasMacs
                ? "Pick one from the list to open it here. To open it in its own window, touch and hold the row, then choose Open in New Window."
                : "Add a Mac in the list first. Then choose a session or desktop here.")
        }
        .accessibilityIdentifier("workspace.placeholder")
        // Banners from sessions open in other windows still show here (CONTEXT D-21).
        .overlay(alignment: .top) {
            ActivityBanner().padding(.top, 8).padding(.horizontal, 16)
        }
    }
}
