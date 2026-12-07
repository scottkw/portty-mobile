import Foundation
import Observation
import PorttyKit
import UIKit

/// App-wide launch routing (CONTEXT D-18, D-19): the surface history, the surface the first window opens at launch
/// and the Home Screen quick actions.
@MainActor
final class AppRouter {
    static let shared = AppRouter()

    static let historyKey = "portty.surfaceHistory"
    /// The only shortcut type the app handles (T-04-13).
    static let shortcutType = "app.portty.mobile.open"

    private let defaults: UserDefaults
    private let isPhone: Bool
    private let timing: LaunchTiming
    private(set) var history: SurfaceHistory
    private weak var directory: HostDirectory?
    private var published: [QuickActionItem]?
    /// A quick action that arrived before its window existed (cold launch), and the window that took it.
    private var pendingAction: SurfaceRef?
    private var pendingClaim: UUID?
    /// The cold-launch item can arrive twice (app delegate, then scene delegate); only its first delivery counts.
    private var coldAction: SurfaceRef?

    init(defaults: UserDefaults = .standard, isPhone: Bool = UIDevice.current.userInterfaceIdiom == .phone,
         timing: LaunchTiming = .shared) {
        self.defaults = defaults
        self.isPhone = isPhone
        self.timing = timing
        history = SurfaceHistory.decode(defaults.data(forKey: Self.historyKey))
    }

    /// Once, from PorttyApp.init (after the DEBUG reset): quick actions follow the cached host list from now on.
    func attach(directory: HostDirectory) {
        self.directory = directory
        observeEntries()
        publish()
    }

    /// The surface a new window starts with. A cold-launch quick action comes first (taken by one window). Otherwise,
    /// on iPhone it is the last surface (D-18: open when the app was left, O-2); the scene's restored value is ignored
    /// there because the history is the same thing kept by the app. On iPad each window restores its own surface (D-05).
    /// A window this run asked for (WindowOpener) shows what it was opened with: the iPhone Duo is a phone with windows.
    /// Repeatable for one window id, because SwiftUI may build and drop several window models before keeping one.
    func launchSurface(windowID: UUID, restored: SurfaceRef?) -> SurfaceRef? {
        if WindowOpener.openedThisRun.contains(windowID) { return restored }
        // shortcut: on an iPad cold launch with several restored windows, the first window built takes the action,
        // not necessarily the scene that received it; match on the scene if that ever matters.
        if let pendingAction, pendingClaim == nil || pendingClaim == windowID {
            pendingClaim = windowID
            return pendingAction
        }
        return isPhone ? history.lastSurface : restored
    }

    /// The window's first activation: record what it opened at launch and arm the launch timing.
    func windowStarted(_ windowID: UUID, surface: SurfaceRef?) {
        if pendingClaim == windowID {
            pendingAction = nil
            pendingClaim = nil
        }
        timing.arm(surface != nil)
        if let surface { recordOpened(surface) }
    }

    func recordOpened(_ ref: SurfaceRef) {
        history.opened(ref)
        save()
        publish()
    }

    func recordReturnedToList() {
        guard history.lastSurface != nil else { return }
        history.returnedToList()
        save()
    }

    // MARK: Quick actions (CONTEXT D-19)

    /// A Home Screen quick action, cold (no window yet) or warm (the window that received it). Anything that is not
    /// the app's own type with a payload SurfaceRef accepts does nothing (forged or from an older format).
    @discardableResult
    func perform(_ item: UIApplicationShortcutItem, in window: WorkspaceModel?) -> Bool {
        guard item.type == Self.shortcutType, let data = item.userInfo?["surface"] as? Data,
              let ref = SurfaceRef.decode(data) else { return false }
        if let window {
            // iPhone: replaces the open surface. iPad: the window that received the action.
            window.open(ref)
        } else if ref != coldAction {
            // shortcut: the same item delivered cold again in this process is ignored; key on the scene session if a
            // repeat ever needs to count.
            coldAction = ref
            pendingAction = ref
            pendingClaim = nil
        }
        return true
    }

    /// The registered window showing in `scene`, if its view is in that scene yet.
    func window(for scene: UIScene) -> WorkspaceModel? {
        SceneRegistry.shared.all.first { $0.windowScene === scene }
    }

    /// The userInfo holds only the encoded SurfaceRef (CONTEXT D-03): no capability, token or URL.
    static func shortcutItem(for item: QuickActionItem) -> UIApplicationShortcutItem {
        UIApplicationShortcutItem(
            type: shortcutType, localizedTitle: item.title, localizedSubtitle: item.subtitle,
            icon: UIApplicationShortcutIcon(systemImageName: item.symbolName),
            userInfo: ["surface": item.surface.encoded() as NSData])
    }

    private func publish() {
        guard let directory else { return }
        let hosts = directory.entries.map {
            QuickActionHost(host: $0.host, displayName: $0.host.displayName, sessions: $0.sessions, desktopCapable: $0.desktopAlways)
        }
        let items = ShortcutItemBuilder.items(history: history, hosts: hosts)
        guard items != published else { return }
        published = items
        UIApplication.shared.shortcutItems = items.map(Self.shortcutItem(for:))
    }

    /// Re-armed after each change; the hop to the main actor coalesces a burst of changes into one publish.
    private func observeEntries() {
        guard let directory else { return }
        withObservationTracking {
            _ = directory.entries
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.publish()
                self?.observeEntries()
            }
        }
    }

    private func save() {
        defaults.set(history.encoded(), forKey: Self.historyKey)
    }
}
