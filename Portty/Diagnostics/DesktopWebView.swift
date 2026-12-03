#if DEBUG
import SwiftUI
import WebKit

/// The Mac-served desktop (S6, S7) or web terminal (S3d) page: Phase 1 spike tooling, Debug builds only (DESK-13).
/// The only file that loads a URL into a web view (boundary gate); no Release (TestFlight, App Store) build has it.
/// The URL carries a capability: it is never logged or displayed, and dismissing the sheet drops it with the view.
struct DesktopWebView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // Assumption A4: the iPhone default is false, so both are set explicitly.
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        // No capability, cookie or cache outlives the sheet.
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: configuration)
        #if DEBUG
        // T-01-14: a Release (TestFlight) build is not inspectable.
        web.isInspectable = true
        #endif
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    static func dismantleUIView(_ web: WKWebView, coordinator: ()) {
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
    }
}
#endif
