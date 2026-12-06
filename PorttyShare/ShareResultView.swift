import SwiftUI

/// What the share extension did with the shared item (UI-SPEC "Share Extension"). Follows the system appearance.
enum ShareResult: Equatable {
    case saved(macName: String)
    case notGuestLink
    case saveFailed
}

struct ShareResultView: View {
    let result: ShareResult?
    let done: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                if let result {
                    content(result)
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Portty")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: done).disabled(result == nil)
                }
            }
        }
    }

    private func content(_ result: ShareResult) -> some View {
        let saved = if case .saved = result { true } else { false }
        let (title, message): (String, String) = switch result {
        case .saved(let macName): ("Link saved", "Open Portty to connect to \(macName).")
        case .notGuestLink:
            ("Not a Share Desktop link",
             "Portty can open Share Desktop links from a Mac running Portty. Ask the person at the Mac to copy the link again.")
        case .saveFailed: ("Couldn't save the link", "Try sharing it again.")
        }
        return VStack(spacing: 16) {
            Image(systemName: saved ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 48))
                .foregroundStyle(saved ? .green : .orange)
                .accessibilityHidden(true)
            Text(title).font(.headline)
            Text(message).font(.body)
        }
        .multilineTextAlignment(.center)
        .padding(16)
        .accessibilityElement(children: .combine)
    }
}
