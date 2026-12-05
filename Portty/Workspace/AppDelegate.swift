import UIKit

/// Home Screen quick actions in the SwiftUI lifecycle (CONTEXT D-19, RESEARCH Pattern 3). SwiftUI still owns every
/// window; the scene delegate only receives the actions.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        // Cold launch: the item arrives here, before any window exists (RESEARCH Pitfall 9).
        if let item = options.shortcutItem { AppRouter.shared.perform(item, in: nil) }
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        if connectingSceneSession.role == .windowApplication {
            configuration.delegateClass = QuickActionSceneDelegate.self
        }
        return configuration
    }
}

final class QuickActionSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        // RESEARCH A2: in case the cold-launch item is delivered here instead (AppRouter ignores a second delivery).
        if let item = connectionOptions.shortcutItem { AppRouter.shared.perform(item, in: nil) }
    }

    /// Warm launch: the app is running, so the window showing in this scene opens the surface.
    func windowScene(
        _ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let router = AppRouter.shared
        completionHandler(router.perform(shortcutItem, in: router.window(for: windowScene) ?? SceneRegistry.shared.all.first))
    }
}
