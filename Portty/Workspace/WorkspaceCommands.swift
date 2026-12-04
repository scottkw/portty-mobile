import PorttyKit
import SwiftUI

/// The app's Cmd shortcuts as menu commands (CONTEXT D-12), so iPadOS lists them in the menu bar. Each acts on the
/// focused window's WorkspaceModel. They live above the terminal view, so SwiftTerm's canPerformAction never blocks
/// them (#483). Close Window, Copy and Paste are system-provided; no chord without Cmd is bound (D-13).
/// While a desktop captures the keyboard every command here except Release Keyboard is disabled (CONTEXT D-15).
struct WorkspaceCommands: Commands {
    @FocusedValue(WorkspaceModel.self) private var workspace: WorkspaceModel?
    /// The focused window's desktop, set by DesktopScreen only while it shows.
    @FocusedValue(DesktopSessionModel.self) private var desktop: DesktopSessionModel?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows

    private var capturing: Bool { desktop?.captureKeyboard == true }

    var body: some Commands {
        let capturing = capturing
        CommandGroup(after: .newItem) {
            // iPad only (CONTEXT D-04): iPhone has one window.
            if supportsMultipleWindows {
                Button("New Window") {
                    if let workspace {
                        WindowOpener(openWindow: openWindow, workspace: workspace).open(nil)
                    } else {
                        openWindow(value: WindowValue(id: UUID(), surface: nil))
                    }
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(capturing)
            }
        }
        // The system Edit > Find menu owns Cmd+F while a text input (the terminal) has focus, so Find in Scrollback
        // never fired there (Simulator trace, plan 04-05). Find in Scrollback replaces it.
        CommandGroup(replacing: .textEditing) {}
        CommandMenu("Go") {
            let count = workspace?.sidebarItems.count ?? 0
            // Only the first 9 rows get numbers; the rest are reached from the sidebar or Next Item.
            ForEach(1...9, id: \.self) { n in
                Button(workspace?.goItemTitle(n) ?? "Item \(n)") { workspace?.openSidebarItem(n - 1) }
                    .keyboardShortcut(KeyEquivalent(Character(String(n))), modifiers: .command)
                    .disabled(capturing || n > count)
            }
            Divider()
            Button("Previous Item") { workspace?.selectPreviousItem() }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(capturing || count == 0)
            Button("Next Item") { workspace?.selectNextItem() }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(capturing || count == 0)
        }
        CommandMenu("Terminal") {
            let terminal = workspace?.hasTerminalSurface == true && !capturing
            Button("Find in Scrollback") { workspace?.requestFind() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(!terminal)
            Divider()
            Button("Larger Font") { workspace?.adjustFont(1) }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(!terminal)
            Button("Smaller Font") { workspace?.adjustFont(-1) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(!terminal)
            Button("Reset Font Size") { workspace?.resetFont() }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(!terminal)
        }
        CommandMenu("Desktop") {
            // iPad only (UI-SPEC U-05); a live desktop in Control can capture.
            if UIDevice.current.userInterfaceIdiom == .pad {
                Toggle("Capture Keyboard", isOn: Binding(get: { capturing }, set: { if $0 { desktop?.startCapture() } }))
                    .disabled(capturing || desktop?.canSendKeys != true)
                // The one command never suspended (T-04-28).
                Button("Release Keyboard") { desktop?.releaseCapture(reason: .menu) }
                    .keyboardShortcut(.return, modifiers: [.control, .option, .command])
                    .disabled(!capturing)
            }
        }
    }
}
