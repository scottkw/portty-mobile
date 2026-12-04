import UIKit

/// Every haptic in the app goes through one sink, so tests can assert what was requested (CONTEXT D-22). No setting:
/// the system haptic settings apply, and devices without a haptic engine (most iPads) do nothing by themselves.
@MainActor
protocol HapticSink: AnyObject {
    /// A key bar or key row press.
    func impact()
    /// A one-shot modifier armed or disarmed.
    func selection()
    /// The connection recovered after the Reconnecting banner was shown.
    func success()
    /// A final state appeared.
    func warning()
}

@MainActor
final class LiveHapticSink: HapticSink {
    static let shared = LiveHapticSink()

    private let light = UIImpactFeedbackGenerator(style: .light)
    private let selector = UISelectionFeedbackGenerator()
    private let notifier = UINotificationFeedbackGenerator()

    private init() {
        light.prepare()
    }

    func impact() {
        light.impactOccurred()
        light.prepare()
    }

    func selection() {
        selector.selectionChanged()
    }

    func success() {
        notifier.notificationOccurred(.success)
    }

    func warning() {
        notifier.notificationOccurred(.warning)
    }
}
