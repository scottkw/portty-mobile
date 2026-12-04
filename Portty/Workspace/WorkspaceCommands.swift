import SwiftUI

/// The app's Cmd shortcuts as menu commands (CONTEXT D-12), so iPadOS lists them in the menu bar. Each acts on the
/// focused window's WorkspaceModel. They live above the terminal view, so SwiftTerm's canPerformAction never blocks
/// them (#483). Close Window, Copy and Paste are system-provided; no chord without Cmd is bound (D-13).
struct WorkspaceCommands: Commands {
    @FocusedValue(WorkspaceModel.self) private var workspace: WorkspaceModel?

    var body: some Commands {
        // The system Edit > Find menu owns Cmd+F while a text input (the terminal) has focus, so Find in Scrollback
        // never fired there (Simulator trace, plan 04-05). Find in Scrollback replaces it.
        CommandGroup(replacing: .textEditing) {}
        CommandMenu("Terminal") {
            Button("Find in Scrollback") { workspace?.requestFind() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(workspace?.hasTerminalSurface != true)
        }
    }
}
