import PorttyKit
import UIKit
import UniformTypeIdentifiers

/// Principal class of the Portty Share Extension. It reads the first URL in the shared item, validates it with the
/// app's GuestLink rules and saves it as the pending link. It never opens the app, never connects and never touches
/// the system clipboard (CONTEXT D-13, RESEARCH Q2).
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        Task { await handleShare() }
    }

    private func handleShare() async {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        if case .success(let link) = GuestLink.parse(await firstSharedText(providers) ?? "") {
            try? PendingLinkWriter.save(link)
        }
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// A web URL wins over plain text; the first provider that has one decides.
    private func firstSharedText(_ providers: [NSItemProvider]) async -> String? {
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let url = await load(URL.self, from: provider) { return url.absoluteString }
        }
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let text = await load(String.self, from: provider) { return text }
        }
        return nil
    }

    private func load<T: _ObjectiveCBridgeable & Sendable>(_ type: T.Type, from provider: NSItemProvider) async -> T?
    where T._ObjectiveCType: NSItemProviderReading {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: type) { value, _ in continuation.resume(returning: value) }
        }
    }
}
