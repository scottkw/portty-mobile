import PorttyKit
import SwiftUI
import UniformTypeIdentifiers

/// The Clipboard popover (UI-SPEC Clipboard popover, CONTEXT D-19): text moves between this device and the Mac only when
/// the user taps here. It closes when the transfer finishes; outcomes show as toasts on the screen.
struct DesktopClipboardPopover: View {
    let model: DesktopSessionModel
    @Environment(\.dismiss) private var dismiss

    static let caption =
        "Cmd+C and Cmd+V on the Mac use the Mac's own clipboard. Use these to move text between this device and the Mac."

    var body: some View {
        let busy = model.clipTransfer != nil || model.availability(.clipboard).disabled
        VStack(alignment: .leading, spacing: 16) {
            Text("Clipboard").font(.headline)
            Button("Copy from Mac", systemImage: "doc.on.doc") { model.copyFromMac() }
                .buttonStyle(.bordered)
                .disabled(busy)
                .accessibilityIdentifier("desktop.clipboard.copy")
            Text(Self.caption).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(idealWidth: 320, alignment: .leading)
        .presentationCompactAdaptation(.popover)
        .onChange(of: model.clipTransfer == nil) { _, idle in
            if idle { dismiss() }
        }
    }
}

/// The desktop's only pasteboard access: one write, never a read (DESK-07, UI-SPEC U-11).
enum DesktopPasteboard {
    /// Local only: the Mac's text never reaches Universal Clipboard on the user's other devices.
    static func write(_ text: String) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
    }
}
