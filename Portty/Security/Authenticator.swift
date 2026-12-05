import Foundation
import LocalAuthentication

/// What the device can use to confirm its owner (UI-SPEC Settings > Security copy adapts to it).
enum LockAvailability: Equatable {
    case faceID, touchID, passcode
    /// No device passcode is set, so the lock cannot be turned on.
    case unavailable

    /// "{Face ID}" in the UI-SPEC copy.
    var noun: String {
        switch self {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .passcode, .unavailable: "your passcode"
        }
    }

    var toggleTitle: String {
        switch self {
        case .faceID: "Require Face ID"
        case .touchID: "Require Touch ID"
        case .passcode, .unavailable: "Require Passcode"
        }
    }
}

@MainActor
protocol Authenticator {
    var availability: LockAvailability { get }
    func authenticate(reason: String) async -> Bool
}

/// `.deviceOwnerAuthentication`: biometrics with the device passcode as fallback (CONTEXT D-20). A fresh context per
/// call, so a cancelled prompt never poisons the next one.
struct LiveAuthenticator: Authenticator {
    var availability: LockAvailability {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return Self.availability(whenPolicyFails: error)
        }
        // biometryType reports the hardware even when nothing is enrolled; the biometrics policy says it is usable.
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return .passcode }
        switch context.biometryType {
        case .faceID: return .faceID
        case .touchID: return .touchID
        default: return .passcode
        }
    }

    /// Only a missing device passcode makes the lock unavailable (and lets LockCoordinator turn it off). Any other
    /// failure (not interactive, a system error) reads as passcode: the lock stays on and Unlock Portty retries.
    static func availability(whenPolicyFails error: Error?) -> LockAvailability {
        (error as? LAError)?.code == .passcodeNotSet ? .unavailable : .passcode
    }

    func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}

#if DEBUG
/// UI tests only (`-uitest-biometrics match|fail`): the Simulator's Face ID cannot be scripted from XCUITest
/// (RESEARCH Q5). Never compiled into Release (T-04-18).
struct ScriptedAuthenticator: Authenticator {
    let succeeds: Bool
    var availability: LockAvailability { .faceID }

    func authenticate(reason: String) async -> Bool {
        try? await Task.sleep(for: .milliseconds(300))
        return succeeds
    }
}
#endif

@MainActor
func makeDefaultAuthenticator(arguments: [String]? = nil) -> any Authenticator {
    #if DEBUG
    let arguments = arguments ?? UITestArguments.current()
    if let index = arguments.firstIndex(of: "-uitest-biometrics"), index + 1 < arguments.count {
        return ScriptedAuthenticator(succeeds: arguments[index + 1] == "match")
    }
    #endif
    return LiveAuthenticator()
}
