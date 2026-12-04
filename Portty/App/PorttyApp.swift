import SwiftUI
import PorttyKit

@main
struct PorttyApp: App {
    // Home Screen quick actions (QUICK-02): the scene delegate that receives them.
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var directory: HostDirectory
    /// One app-wide monitor; every live window's sessions get the wake (SceneRegistry).
    @State private var pathMonitor: PathMonitor?

    init() {
        LaunchTiming.shared.begin()
        #if DEBUG
        // UI tests (scripts/ui-sim.sh) start from a clean install. Debug builds only, and it only deletes local state:
        // it never adds a credential, a Mac or a setting.
        if ProcessInfo.processInfo.arguments.contains("-uitest-reset") { Self.resetLocalState() }
        #endif
        #if DEBUG
        let scripted = UITestArguments.current().contains("-uitest-scripted")
        let directory = scripted ? UITestMacs.directory() : HostDirectory.live()
        #else
        let directory = HostDirectory.live()
        #endif
        _directory = State(initialValue: directory)
        AppRouter.shared.attach(directory: directory)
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
        // The nonce in WindowValue keeps two windows on one session apart; each window's scene phase and session store
        // live in its WorkspaceRoot.
        WindowGroup(for: WindowValue.self) { $value in
            WorkspaceRoot(window: $value, directory: directory)
                .task {
                    guard pathMonitor == nil else { return }
                    pathMonitor = PathMonitor { SceneRegistry.shared.wakeAll(.network) }
                }
        } defaultValue: {
            WindowValue(id: UUID(), surface: nil)
        }
        .commands { WorkspaceCommands() }
    }
}
