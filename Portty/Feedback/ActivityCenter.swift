import Foundation
import Observation
import PorttyKit
import UIKit

struct ActivityBannerContent: Equatable, Identifiable {
    let id = UUID()
    let surface: SurfaceRef
    let sessionName: String
    let kind: ActivityKind
}

/// The one app-wide activity banner, fed by every connected session (CONTEXT D-21). Foreground only: nothing is
/// posted while the app is in the background, and no notification, sound or haptic is ever made.
@MainActor @Observable
final class ActivityCenter {
    static let shared = ActivityCenter()
    static let visibleFor = Duration.seconds(4)

    private(set) var current: ActivityBannerContent?
    @ObservationIgnored private let isForeground: @MainActor () -> Bool

    init(isForeground: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }) {
        self.isForeground = isForeground
    }

    /// A newer banner replaces the one on screen; each goes away by itself after 4 s (UI-SPEC U-08).
    func post(surface: SurfaceRef, sessionName: String, kind: ActivityKind) {
        guard isForeground() else { return }
        let content = ActivityBannerContent(surface: surface, sessionName: sessionName, kind: kind)
        current = content
        Task { [weak self] in
            try? await Task.sleep(for: Self.visibleFor)
            self?.dismiss(id: content.id)
        }
    }

    func dismiss(id: UUID) {
        if current?.id == id { current = nil }
    }
}
