import SwiftUI

@main
struct PorttyApp: App {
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
            #if DIAGNOSTICS
            DiagnosticsView()
            #else
            Text("Portty")
            #endif
        }
    }
}
