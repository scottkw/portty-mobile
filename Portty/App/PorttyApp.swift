import SwiftUI

@main
struct PorttyApp: App {
    @State private var directory = HostDirectory.live()

    init() {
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
        }
    }
}
