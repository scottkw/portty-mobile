import SwiftUI

@main
struct PorttyApp: App {
    @State private var directory = HostDirectory.live()
    @State private var store = TerminalSessionStore()
    @State private var pathMonitor: PathMonitor?
    @Environment(\.scenePhase) private var scenePhase

    init() {
        TerminalTheme.registerBundledFonts()
        #if DIAGNOSTICS
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-diagnostics-autorun") {
            DiagnosticsModel.autorun(arguments: arguments)
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            HostListView(directory: directory)
                .environment(store)
                .task {
                    guard pathMonitor == nil else { return }
                    let store = store
                    pathMonitor = PathMonitor { store.wakeAll(.network) }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.wakeAll(.foreground) }
        }
    }
}
