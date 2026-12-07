import SwiftUI
import PorttyKit

@main
struct PorttyApp: App {
    // Home Screen quick actions (QUICK-02): the scene delegate that receives them.
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var directory: HostDirectory
    @State private var demoMode: DemoMode
    #if GUEST_LINKS
    @State private var guestLinks: GuestLinks
    #endif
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
        let uitestArguments = UITestArguments.current()
        let directory = UITestFixture.named(in: uitestArguments)?.directory()
            ?? (uitestArguments.contains("-uitest-scripted") ? UITestMacs.directory() : HostDirectory.live())
        #else
        let directory = HostDirectory.live()
        #endif
        _directory = State(initialValue: directory)
        let demoMode = DemoMode()
        #if DEBUG
        // XCUITest only, in addition to the visible Try Demo Mode (CONTEXT D-07).
        if UITestArguments.current().contains("-uitest-demo") { demoMode.enter() }
        #endif
        _demoMode = State(initialValue: demoMode)
        #if GUEST_LINKS
        #if DEBUG
        UITestPendingLink.plant(in: UITestArguments.current())
        #endif
        var guestLinks = GuestLinks()
        #if DEBUG
        // XCUITest only: guest links open on a scripted share server, never a real Mac.
        if let backend = UITestGuest.makeBackend(in: UITestArguments.current()) {
            guestLinks = GuestLinks(makeBackend: backend)
        }
        #endif
        _guestLinks = State(initialValue: guestLinks)
        #endif
        AppRouter.shared.attach(directory: directory)
        TerminalTheme.registerBundledFonts()
        #if DIAGNOSTICS
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-diagnostics-autorun") {
            DiagnosticsModel.autorun(arguments: arguments)
        }
        #endif
    }

    /// DIAGNOSTICS only: `-duo-probe` makes the iPhone Duo probe the window content (scripts/duo-probe.sh).
    private static let duoProbe: Bool = {
        #if DIAGNOSTICS
        ProcessInfo.processInfo.arguments.contains("-duo-probe")
        #else
        false
        #endif
    }()

    #if DEBUG
    private static func resetLocalState() {
        try? FileManager.default.removeItem(at: HostCacheFile.defaultURL)
        try? KeychainCredentialStore().delete()
        #if GUEST_LINKS
        try? GuestLinkStore().deleteAll()
        #endif
        if let domain = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: domain) }
    }
    #endif

    var body: some Scene {
        // The nonce in WindowValue keeps two windows on one session apart; each window's scene phase and session store
        // live in its WorkspaceRoot.
        WindowGroup(for: WindowValue.self) { $value in
            Group {
                if Self.duoProbe {
                    #if DIAGNOSTICS
                    DuoProbeView()
                    #endif
                } else if let demo = demoMode.directory {
                    // Demo surfaces never reach the scene value, so no launch restores one (Demo Mode always starts off).
                    WorkspaceRoot(window: .constant(WindowValue(id: value.id, surface: nil)), directory: demo)
                        .transition(.opacity)
                } else {
                    WorkspaceRoot(window: $value, directory: directory)
                        .transition(.opacity)
                }
            }
            #if DEBUG
            // Both WorkspaceRoot branches (row X7 launches into the demo one).
            .modifier(SplitHalfEmulation())
            #endif
            .environment(demoMode)
            #if GUEST_LINKS
            .environment(guestLinks)
            #endif
            .task {
                guard pathMonitor == nil else { return }
                let directory = directory
                pathMonitor = PathMonitor {
                    SceneRegistry.shared.wakeAll(.network)
                    directory.refreshInterface()
                }
            }
        } defaultValue: {
            WindowValue(id: UUID(), surface: nil)
        }
        .commands { WorkspaceCommands() }
    }
}
