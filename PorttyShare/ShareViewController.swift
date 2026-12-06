import PorttyKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Principal class of the Portty Share Extension. It reads the first URL in the shared item, validates it with the
/// app's GuestLink rules (SharedLinkIntake), saves it as the pending link and says so. It never opens the app, never
/// connects and never touches the system clipboard (CONTEXT D-13, RESEARCH Q2).
final class ShareViewController: UIViewController {
    private lazy var host = UIHostingController(rootView: resultView(nil))

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { host.rootView = resultView(await handleShare()) }
    }

    private func resultView(_ result: ShareResult?) -> ShareResultView {
        ShareResultView(result: result) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
    }

    private func handleShare() async -> ShareResult {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        guard case .success(let link) = await intake(providers) else { return .notGuestLink }
        do {
            try PendingLinkWriter.save(link)
            return .saved(macName: link.displayName)
        } catch {
            return .saveFailed
        }
    }

    /// A web URL wins over plain text; the first provider that has one decides.
    private func intake(_ providers: [NSItemProvider]) async -> Result<GuestLink, SharedLinkIntakeError> {
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let url = await load(URL.self, from: provider) { return SharedLinkIntake.from(url: url) }
        }
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let text = await load(String.self, from: provider) { return SharedLinkIntake.from(text: text) }
        }
        return .failure(.noLink)
    }

    private func load<T: _ObjectiveCBridgeable & Sendable>(_ type: T.Type, from provider: NSItemProvider) async -> T?
    where T._ObjectiveCType: NSItemProviderReading {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: type) { value, _ in continuation.resume(returning: value) }
        }
    }
}
