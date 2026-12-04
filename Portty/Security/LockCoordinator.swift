import Foundation
import SwiftUI
import UIKit

/// The app lock (QUICK-03, CONTEXT D-20): one lock state for every window. When on, the app locks at cold launch and
/// every time it enters the background, with no grace period (O-3 default). Only the on/off setting is stored, in
/// UserDefaults; no secret ever is. Nothing here gates `WorkspaceModel.open`: surfaces connect behind the cover.
@MainActor @Observable
final class LockCoordinator {
    enum State: Equatable {
        case unlocked
        case locked(failed: Bool)
        case authenticating
    }

    enum CoverKind: Equatable {
        case lock, privacy
    }

    static let shared = LockCoordinator()
    static let enabledKey = "portty.appLock.enabled"

    private(set) var state: State = .unlocked
    private(set) var isEnabled: Bool
    /// Turning the lock on failed to confirm the owner (Settings footer).
    private(set) var enableFailed = false
    /// How many times the app has locked; UI tests read it because a match lifts the cover within 0.3 s.
    private(set) var lockCount = 0

    @ObservationIgnored private let authenticator: any Authenticator
    @ObservationIgnored private let defaults: UserDefaults
    /// Bumped by every lock and every attempt, so a prompt the system cancels on backgrounding cannot unlock.
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    init(authenticator: (any Authenticator)? = nil, defaults: UserDefaults = .standard,
         notifications: NotificationCenter = .default) {
        self.authenticator = authenticator ?? makeDefaultAuthenticator()
        self.defaults = defaults
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        if isEnabled { lock() }  // cold launch
        observer = notifications.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appEnteredBackground() }
        }
    }

    var availability: LockAvailability { authenticator.availability }

    func appEnteredBackground() {
        if isEnabled { lock() }
    }

    /// Called by every scene that becomes active. Starts the prompt only from an active scene (RESEARCH A8), once,
    /// and never again by itself after a cancel or failure: the Unlock Portty button retries.
    func sceneBecameActive() {
        if state == .locked(failed: false) { authenticate() }
    }

    func unlockTapped() {
        if case .locked = state { authenticate() }
    }

    /// Per-scene cover: the lock cover while locked, else the privacy cover whenever the scene is not active, so the
    /// app-switcher snapshot shows nothing (CONTEXT D-20 as written).
    func coverKind(phase: ScenePhase) -> CoverKind? {
        guard isEnabled else { return nil }
        if state != .unlocked { return .lock }
        return phase == .active ? nil : .privacy
    }

    /// Turning on confirms the owner once; a failure leaves it off with the footer message.
    @discardableResult
    func setEnabled(_ on: Bool) async -> Bool {
        enableFailed = false
        guard on else {
            store(false)
            attempt += 1
            state = .unlocked
            return true
        }
        guard !isEnabled else { return true }
        guard availability != .unavailable,
              await authenticator.authenticate(reason: "Confirm it's you to turn on the lock.") else {
            enableFailed = true
            return false
        }
        store(true)
        return true
    }

    var toggleDisabled: Bool { !isEnabled && availability == .unavailable }

    var footer: String {
        if enableFailed { return "Couldn't confirm it's you. The lock is still off." }
        switch availability {
        case .unavailable: return "Set a passcode on this device to turn this on."
        case .passcode: return "Portty asks for your device passcode when you open it or come back to it."
        case .faceID, .touchID:
            return "Portty asks for \(availability.noun) when you open it or come back to it. Your device passcode works too."
        }
    }

    private func lock() {
        attempt += 1
        lockCount += 1
        state = .locked(failed: false)
    }

    private func store(_ on: Bool) {
        isEnabled = on
        defaults.set(on, forKey: Self.enabledKey)
    }

    private func authenticate() {
        // The device passcode was removed after the lock went on: nothing can confirm the owner, and keeping the
        // lock would shut them out of the app for good. Turn it off (the passcode is the real boundary, T-04-19).
        if availability == .unavailable {
            store(false)
            state = .unlocked
            return
        }
        attempt += 1
        let mine = attempt
        state = .authenticating
        Task {
            let ok = await authenticator.authenticate(reason: "Unlock Portty to see your sessions.")
            guard mine == attempt, state == .authenticating else { return }
            state = ok ? .unlocked : .locked(failed: true)
        }
    }
}
