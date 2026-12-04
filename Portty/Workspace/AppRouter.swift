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

    private let defaults: UserDefaults
    private let isPhone: Bool
    private let timing: LaunchTiming
    private(set) var history: SurfaceHistory
    private weak var directory: HostDirectory?

    init(defaults: UserDefaults = .standard, isPhone: Bool = UIDevice.current.userInterfaceIdiom == .phone,
         timing: LaunchTiming = .shared) {
        self.defaults = defaults
        self.isPhone = isPhone
        self.timing = timing
        history = SurfaceHistory.decode(defaults.data(forKey: Self.historyKey))
    }

    /// Once, from PorttyApp.init (after the DEBUG reset).
    func attach(directory: HostDirectory) {
        self.directory = directory
    }

    /// The surface a new window starts with. On iPhone it is the last surface (D-18: open when the app was left, O-2);
    /// the scene's restored value is ignored there because the history is the same thing kept by the app. On iPad
    /// each window restores its own surface (D-05). Pure, because SwiftUI may build and drop several window models.
    func launchSurface(windowID: UUID, restored: SurfaceRef?) -> SurfaceRef? {
        isPhone ? history.lastSurface : restored
    }

    /// The window's first activation: record what it opened at launch and arm the launch timing.
    func windowStarted(_ windowID: UUID, surface: SurfaceRef?) {
        timing.arm(surface != nil)
        if let surface { recordOpened(surface) }
    }

    func recordOpened(_ ref: SurfaceRef) {
        history.opened(ref)
        save()
    }

    func recordReturnedToList() {
        guard history.lastSurface != nil else { return }
        history.returnedToList()
        save()
    }

    private func save() {
        defaults.set(history.encoded(), forKey: Self.historyKey)
    }
}
