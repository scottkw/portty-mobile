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
    static let viewOnlyCaption = "Turn on Control to paste to the Mac."

    var body: some View {
        let busy = model.clipTransfer != nil || model.availability(.clipboard).disabled
        VStack(alignment: .leading, spacing: 16) {
            Text("Clipboard").font(.headline)
            Button("Copy from Mac", systemImage: "doc.on.doc") {
                model.copyFromMac()
                // Nothing started (Demo Mode's note): close so the toast shows.
                if model.clipTransfer == nil { dismiss() }
            }
                .buttonStyle(.bordered)
                .disabled(busy)
                .accessibilityIdentifier("desktop.clipboard.copy")
            HStack {
                Text("Paste to Mac")
                Spacer()
                if model.desktopMode == .demo {
                    // Demo Mode never reads the pasteboard, so no system paste control: the button only shows the note.
                    Button("Paste") {
                        model.pasteToMac("")
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                    .disabled(busy || model.mode != .control)
                    .accessibilityIdentifier("desktop.clipboard.paste")
                } else {
                    // The system control, standalone: iOS hands over the text on this tap with no Allow Paste prompt
                    // (RESEARCH Pitfall 9). Its label is the system's own "Paste". The closure may run off the main actor.
                    PasteButton(payloadType: String.self) { @Sendable strings in
                        Task { @MainActor in
                            model.pasteToMac(strings.first ?? "")
                            // Refused on the device (empty or too large): nothing runs, so close now; the toast says why.
                            if model.clipTransfer == nil { dismiss() }
                        }
                    }
                    .disabled(busy || model.mode != .control)
                    .accessibilityIdentifier("desktop.clipboard.paste")
                }
            }
            if model.mode != .control {
                Text(viewOnlyCaption).font(.footnote).foregroundStyle(.secondary)
            }
            Text(Self.caption).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(idealWidth: 320, alignment: .leading)
        .presentationCompactAdaptation(.popover)
        .onChange(of: model.clipTransfer == nil) { _, idle in
            if idle { dismiss() }
        }
    }

    /// A guest without control can't turn it on: the person at the Mac has to allow it.
    private var viewOnlyCaption: String {
        #if GUEST_LINKS
        if model.isGuest, model.rights?.control != true { return GuestCopy.pasteNeedsControl }
        #endif
        return Self.viewOnlyCaption
    }
}

/// The desktop's only pasteboard access: one write, never a read (DESK-07, UI-SPEC U-11).
enum DesktopPasteboard {
    /// Local only: the Mac's text never reaches Universal Clipboard on the user's other devices.
    static func write(_ text: String) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
    }
}
