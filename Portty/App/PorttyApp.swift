import SwiftUI

@main
struct PorttyApp: App {
    @State private var directory: HostDirectory
    @State private var store = TerminalSessionStore()
    @State private var pathMonitor: PathMonitor?
    @Environment(\.scenePhase) private var scenePhase

    init() {
        #if DEBUG
        // UI tests (scripts/ui-sim.sh) start from a clean install. Debug builds only, and it only deletes local state:
        // it never adds a credential, a Mac or a setting.
        if ProcessInfo.processInfo.arguments.contains("-uitest-reset") { Self.resetLocalState() }
        #endif
        #if DEBUG
        let scripted = ProcessInfo.processInfo.arguments.contains("-uitest-scripted")
        _directory = State(initialValue: scripted ? UITestMacs.directory() : HostDirectory.live())
        #else
        _directory = State(initialValue: HostDirectory.live())
        #endif
        TerminalTheme.registerBundledFonts()
        #if DIAGNOSTICS
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-diagnostics-autorun") {
            DiagnosticsModel.autorun(arguments: arguments)
        }
        #endif
    }

    #if DEBUG
    private static func resetLocalState() {
        try? FileManager.default.removeItem(at: HostCacheFile.defaultURL)
        try? KeychainCredentialStore().delete()
        if let domain = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: domain) }
    }
    #endif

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
