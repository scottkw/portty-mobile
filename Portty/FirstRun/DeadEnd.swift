import Foundation

/// Every host-list dead end (UI-SPEC "Dead ends (STORE-02)", CONTEXT D-04): a title (a Mac row's status label), the
/// cause then the next step, and the actions that help. Guest final states (05-09) follow the same shape (D-05).
/// No message says a Mac is asleep as a fact: it is always "offline or asleep".
enum DeadEnd: Equatable {
    case noMacFound, keyExpired, keyExpiring(days: Int), clientRejected, macAsleep, tailscaleOff, otherAccount,
         notRunningPortty, nothingShared, nothingSharedHedged, refreshFailed

    enum Action: Equatable {
        case refreshMacs, setupHelp, tryDemo, replaceKey, checkMacAgain, getTailscale, getPortty

        var title: String {
            switch self {
            case .refreshMacs: "Refresh Macs"
            case .setupHelp: "Setup Help"
            case .tryDemo: "Try Demo Mode"
            case .replaceKey: "Replace Key"
            case .checkMacAgain: "Check Mac Again"
            case .getTailscale: ChecklistRow.Action.getTailscale.title
            case .getPortty: ChecklistRow.Action.getPortty.title
            }
        }

        /// The App Store or portty.app link, the same fixed URL and hint the checklist row uses.
        var link: ChecklistRow.Action? {
            switch self {
            case .getTailscale: .getTailscale
            case .getPortty: .getPortty
            default: nil
            }
        }
    }

    var title: String {
        switch self {
        case .noMacFound: "No online Macs found"
        case .keyExpired: "Tailscale key expired"
        case .keyExpiring(0): "Tailscale key expires today"
        case .keyExpiring(1): "Tailscale key expires in 1 day"
        case .keyExpiring(let days): "Tailscale key expires in \(days) days"
        case .clientRejected: "Tailscale client stopped working"
        case .macAsleep: "Can't reach"
        case .tailscaleOff: "Tailscale off"
        case .otherAccount: "Other account"
        case .notRunningPortty: "Not running Portty"
        case .nothingShared: "Nothing shared"
        case .nothingSharedHedged: "Nothing shared, or Portty isn't running"
        case .refreshFailed: "Couldn't reach Tailscale to refresh. Showing your last list."
        }
    }

    /// Empty only for the refresh-failed row, whose title says it all.
    var body: String {
        switch self {
        case .noMacFound:
            "Check that your Mac is awake, runs Portty 2.0 or later, and uses the same Tailscale account as this device. Then pull down to refresh."
        case .keyExpired: "Your cached and typed Macs still work. Replace the key to find new Macs."
        case .keyExpiring: "Replace it to keep finding new Macs."
        case .clientRejected: "Your cached and typed Macs still work. Replace the client to find new Macs."
        case .macAsleep:
            "The Mac didn't answer. It may be offline or asleep. Wake it, and to keep it reachable turn on Wake for network access in System Settings on the Mac. Then check again."
        case .tailscaleOff:
            "This device isn't connected to Tailscale. Open the Tailscale app and connect, then pull down to refresh."
        case .otherAccount:
            "This Mac uses a different Tailscale account. Portty only opens Macs signed in to the same account. Sign in to the same account in the Tailscale app."
        case .notRunningPortty:
            "This device didn't answer like a Mac running Portty. Check the name, and that Portty 2.0 or later is running."
        case .nothingShared:
            "Portty is running, but nothing is shared from this Mac. Share a session in Portty on the Mac, then pull down to refresh."
        case .nothingSharedHedged:
            "This Mac refused the connection. Share a session in Portty on this Mac, or open Portty on it, then pull down to refresh."
        case .refreshFailed: ""
        }
    }

    /// In display order; the first is the prominent one. Other account is never retried, so it has none.
    var actions: [Action] {
        switch self {
        case .noMacFound: [.refreshMacs, .setupHelp, .tryDemo]
        case .keyExpired, .keyExpiring, .clientRejected: [.replaceKey]
        case .macAsleep: [.checkMacAgain]
        case .tailscaleOff: [.getTailscale]
        case .notRunningPortty: [.getPortty]
        case .refreshFailed: [.refreshMacs]
        case .otherAccount, .nothingShared, .nothingSharedHedged: []
        }
    }
}
