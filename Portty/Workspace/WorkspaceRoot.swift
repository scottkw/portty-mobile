import PorttyKit
import SwiftUI

/// One window's root (CONTEXT D-01): a two-column split view at regular width, the Phase 2 stack at compact width.
/// Both read the same `WorkspaceModel`, so crossing the threshold changes only the arrangement.
struct WorkspaceRoot: View {
    @Binding var window: WindowValue
    let directory: HostDirectory
    @State private var workspace: WorkspaceModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase

    init(window: Binding<WindowValue>, directory: HostDirectory) {
        _window = window
        self.directory = directory
        var restored = window.wrappedValue.surface
        #if DEBUG
        // UI tests start clean; onAppear writes the nil back to the scene value.
        if ProcessInfo.processInfo.arguments.contains("-uitest-reset") { restored = nil }
        #endif
        _workspace = State(initialValue: WorkspaceModel(directory: directory, surface: restored))
    }

    var body: some View {
        // A ZStack, not a Group: a Group hands its modifiers to each child, so a size-class swap fired onDisappear
        // (closing the connection) and dropped the sheet.
        ZStack {
            if sizeClass == .regular { split } else { stack }
        }
        .environment(workspace)
        .environment(workspace.store)
        // Above the size-class switch, so a swap keeps an open sheet.
        .sheet(item: $workspace.presentedSheet, onDismiss: {
            if workspace.settingsAfterAdd {
                workspace.settingsAfterAdd = false
                workspace.presentedSheet = .settings
            }
        }) { sheet in
            sheetContent(sheet)
        }
        .onAppear {
            workspace.activate()
            if window.surface != workspace.surface { window.surface = workspace.surface }
        }
        .onDisappear { workspace.close() }
        .onChange(of: scenePhase) { _, phase in workspace.scene(phase) }
        .onChange(of: workspace.surface) { _, surface in
            if window.surface != surface { window.surface = surface }
        }
        .onChange(of: window.surface) { _, surface in
            guard surface != workspace.surface else { return }
            if let surface { workspace.open(surface) } else { workspace.clearSurface() }
        }
    }

    private var split: some View {
        NavigationSplitView {
            HostListView(directory: directory, selection: Binding(
                get: { workspace.surface },
                // A vanished row may clear the selection; only Back to Macs clears the surface.
                set: { if let ref = $0 { workspace.open(ref) } }))
                .accessibilityIdentifier("workspace.sidebar")
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 400)
        } detail: {
            if let ref = workspace.surface {
                surfaceView(ref).id(ref)
            } else {
                DetailPlaceholder(hasMacs: !directory.entries.isEmpty)
            }
        }
    }

    private var stack: some View {
        NavigationStack(path: $workspace.compactPath) {
            HostListView(directory: directory, selection: nil)
                .navigationDestination(for: SurfaceRef.self) { surfaceView($0) }
        }
    }

    @ViewBuilder
    private func surfaceView(_ ref: SurfaceRef) -> some View {
        switch ref.kind {
        case .session:
            if let model = workspace.terminalModel(for: ref) { TerminalScreen(model: model) }
        case .desktop:
            // Phase 3 screen; its connection moves into the workspace in plan 04-08.
            DesktopScreen(host: ref.host, directory: directory)
        }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: WorkspaceModel.Sheet) -> some View {
        switch sheet {
        case .addMacs:
            AddMacsSheet(directory: directory) { workspace.settingsAfterAdd = true }
        case .settings:
            SettingsView(directory: directory)
        case .replace(let kind):
            // Replace mode: the stored credential stays until Tailscale accepts the new one.
            NavigationStack {
                CredentialForm(directory: directory, kind: kind, replacing: true, draft: AddMacsDraft()) {
                    workspace.presentedSheet = nil
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { workspace.presentedSheet = nil } }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationSizing(.form)
        }
    }
}
