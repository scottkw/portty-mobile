import Foundation
import LocalAuthentication
import SwiftUI
import Testing
import UIKit
@testable import Portty

/// The app lock state machine (plan 04-06, QUICK-03): triggers, cover rules, turning it on, and what is stored.
@MainActor
@Suite("LockCoordinatorTests")
struct LockCoordinatorTests {
    /// Answers each prompt when the test says so, and counts prompts.
    @MainActor
    final class TestAuthenticator: Authenticator {
        var availability: LockAvailability = .faceID
        private(set) var prompts = 0
        private var pending: [CheckedContinuation<Bool, Never>] = []

        func authenticate(reason: String) async -> Bool {
            prompts += 1
            return await withCheckedContinuation { pending.append($0) }
        }

        func answer(_ ok: Bool) async {
            while pending.isEmpty { await Task.yield() }
            pending.removeFirst().resume(returning: ok)
            for _ in 0..<20 { await Task.yield() }  // let the coordinator's task apply the answer
        }
    }

    let suite = "LockCoordinatorTests.\(UUID().uuidString)"
    let defaults: UserDefaults
    let center = NotificationCenter()
    let auth = TestAuthenticator()

    init() {
        defaults = UserDefaults(suiteName: suite)!
    }

    /// Lets the coordinator's prompt task start.
    func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    func make(enabled: Bool) -> LockCoordinator {
        if enabled { defaults.set(true, forKey: LockCoordinator.enabledKey) }
        return LockCoordinator(authenticator: auth, defaults: defaults, notifications: center)
    }

    @Test func disabledNeverCoversOrLocks() {
        let lock = make(enabled: false)
        #expect(lock.state == .unlocked)
        for phase in [ScenePhase.active, .inactive, .background] { #expect(lock.coverKind(phase: phase) == nil) }
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        lock.sceneBecameActive()
        #expect(lock.state == .unlocked)
        #expect(auth.prompts == 0)
    }

    @Test func enabledLocksAtInitAndASuccessUnlocks() async {
        let lock = make(enabled: true)
        #expect(lock.state == .locked(failed: false))
        #expect(lock.lockCount == 1)
        lock.sceneBecameActive()
        lock.sceneBecameActive()  // a second window, or a second active event, while the prompt is up
        #expect(lock.state == .authenticating)
        await settle()
        #expect(auth.prompts == 1)
        await auth.answer(true)
        #expect(lock.state == .unlocked)
        #expect(auth.prompts == 1)
    }

    @Test func failureKeepsTheLockAndOnlyUnlockTappedRetries() async {
        let lock = make(enabled: true)
        lock.sceneBecameActive()
        await auth.answer(false)
        #expect(lock.state == .locked(failed: true))
        lock.sceneBecameActive()  // the prompt dismissing makes the scene active again: no prompt loop
        #expect(auth.prompts == 1)
        lock.unlockTapped()
        #expect(lock.state == .authenticating)
        await settle()
        #expect(auth.prompts == 2)
        await auth.answer(true)
        #expect(lock.state == .unlocked)
    }

    @Test func backgroundLocksButInactiveDoesNot() async {
        let lock = make(enabled: true)
        lock.sceneBecameActive()
        await auth.answer(true)
        #expect(lock.coverKind(phase: .inactive) == .privacy)
        #expect(lock.state == .unlocked)  // .inactive alone never locks
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(lock.state == .locked(failed: false))
        #expect(lock.lockCount == 2)
    }

    @Test func aPromptCancelledByBackgroundingCannotUnlockOrFail() async {
        let lock = make(enabled: true)
        lock.sceneBecameActive()
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        await auth.answer(true)  // a stale answer from before the relock
        #expect(lock.state == .locked(failed: false))
        lock.sceneBecameActive()
        await settle()
        #expect(auth.prompts == 2)
    }

    @Test func coverKindFollowsTheLockThenThePhase() async {
        let lock = make(enabled: true)
        for phase in [ScenePhase.active, .inactive, .background] { #expect(lock.coverKind(phase: phase) == .lock) }
        lock.sceneBecameActive()
        #expect(lock.coverKind(phase: .active) == .lock)  // still covered while authenticating
        await auth.answer(true)
        #expect(lock.coverKind(phase: .active) == nil)
        #expect(lock.coverKind(phase: .inactive) == .privacy)
        #expect(lock.coverKind(phase: .background) == .privacy)
    }

    @Test func turningOnNeedsTheOwnerOnce() async {
        let lock = make(enabled: false)
        async let failed = lock.setEnabled(true)
        await auth.answer(false)
        #expect(await failed == false)
        #expect(!lock.isEnabled)
        #expect(lock.footer == "Couldn't confirm it's you. The lock is still off.")

        async let passed = lock.setEnabled(true)
        await auth.answer(true)
        #expect(await passed)
        #expect(lock.isEnabled)
        #expect(lock.state == .unlocked)  // turning it on does not lock the open app
        #expect(lock.footer == "Portty asks for Face ID when you open it or come back to it. Your device passcode works too.")

        #expect(await lock.setEnabled(false))
        #expect(!lock.isEnabled)
        #expect(auth.prompts == 2)
    }

    @Test func turningOffUnlocksAtOnce() async {
        let lock = make(enabled: true)
        #expect(await lock.setEnabled(false))
        #expect(lock.state == .unlocked)
        #expect(lock.coverKind(phase: .background) == nil)
    }

    @Test(arguments: [
        (LockAvailability.faceID, "Require Face ID", false,
         "Portty asks for Face ID when you open it or come back to it. Your device passcode works too."),
        (.touchID, "Require Touch ID", false,
         "Portty asks for Touch ID when you open it or come back to it. Your device passcode works too."),
        (.passcode, "Require Passcode", false, "Portty asks for your device passcode when you open it or come back to it."),
        (.unavailable, "Require Passcode", true, "Set a passcode on this device to turn this on."),
    ])
    func settingsCopyAdaptsToTheDevice(availability: LockAvailability, title: String, disabled: Bool, footer: String) {
        auth.availability = availability
        let lock = make(enabled: false)
        #expect(availability.toggleTitle == title)
        #expect(lock.toggleDisabled == disabled)
        #expect(lock.footer == footer)
    }

    @Test func unavailableNeverPromptsToTurnOn() async {
        auth.availability = .unavailable
        let lock = make(enabled: false)
        #expect(await lock.setEnabled(true) == false)
        #expect(auth.prompts == 0)
        #expect(!lock.isEnabled)
    }

    @Test func aRemovedDevicePasscodeTurnsTheLockOffInsteadOfShuttingTheOwnerOut() {
        let lock = make(enabled: true)
        auth.availability = .unavailable
        lock.sceneBecameActive()
        #expect(lock.state == .unlocked)
        #expect(!lock.isEnabled)
        #expect(auth.prompts == 0)
    }

    /// WR-02: only a removed passcode is unavailable (the case above turns the lock off); any other policy failure keeps
    /// the lock on. The NSError form is what canEvaluatePolicy hands back.
    @Test func onlyPasscodeNotSetIsUnavailable() {
        let unavailable: [Error] = [LAError(.passcodeNotSet), NSError(domain: LAErrorDomain, code: LAError.passcodeNotSet.rawValue)]
        for error in unavailable { #expect(LiveAuthenticator.availability(whenPolicyFails: error) == .unavailable) }
        let other: [Error?] = [nil, LAError(.notInteractive), LAError(.biometryNotEnrolled), NSError(domain: "x", code: -5)]
        for error in other { #expect(LiveAuthenticator.availability(whenPolicyFails: error) == .passcode) }
    }

    @Test func settingIsTheOnlyStoredValue() async {
        let lock = make(enabled: false)
        async let on = lock.setEnabled(true)
        await auth.answer(true)
        _ = await on
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        lock.sceneBecameActive()
        await auth.answer(false)
        lock.unlockTapped()
        await auth.answer(true)
        #expect(defaults.persistentDomain(forName: suite).map { Set($0.keys) } == [LockCoordinator.enabledKey])
        #expect(defaults.bool(forKey: LockCoordinator.enabledKey))
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func scriptedAuthenticatorOnlyFromItsLaunchArgument() {
        #expect(makeDefaultAuthenticator(arguments: ["Portty"]) is LiveAuthenticator)
        #expect((makeDefaultAuthenticator(arguments: ["-uitest-biometrics", "match"]) as? ScriptedAuthenticator)?.succeeds == true)
        #expect((makeDefaultAuthenticator(arguments: ["-uitest-biometrics", "fail"]) as? ScriptedAuthenticator)?.succeeds == false)
    }

    /// F1 (04-13 device row H2): a cover puts away the soft keyboard of a text input in its own window, so the
    /// app-switcher card shows no keyboard, and brings it back when it lifts; a text input in another window keeps it.
    @Test func aCoverParksTheKeyboardInItsWindowAndRestoresIt() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousKey = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let other = UIWindow(windowScene: scene)
        let field = UITextField()
        let otherField = UITextField()
        window.addSubview(field)
        other.addSubview(otherField)
        window.isHidden = false
        other.isHidden = false
        defer {
            window.isHidden = true
            other.isHidden = true
            previousKey?.makeKey()
        }
        let cover = LockCoverHost.CoverWindow()

        window.makeKey()
        #expect(field.becomeFirstResponder())
        cover.show(.privacy, over: window, animated: false)
        #expect(!field.isFirstResponder)
        cover.show(nil, over: nil, animated: false)
        #expect(field.isFirstResponder)

        // Down already: the lift does not raise a keyboard nobody had up.
        _ = field.resignFirstResponder()
        cover.show(.privacy, over: window, animated: false)
        cover.show(nil, over: nil, animated: false)
        #expect(!field.isFirstResponder)

        other.makeKey()
        #expect(otherField.becomeFirstResponder())
        cover.show(.privacy, over: window, animated: false)
        #expect(otherField.isFirstResponder)
        cover.show(nil, over: nil, animated: false)
    }
}
