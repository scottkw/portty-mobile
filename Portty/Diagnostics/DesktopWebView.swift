#if DIAGNOSTICS
import SwiftUI
import WebKit

/// The Mac-served desktop (S6, S7) or web terminal (S3d) page. The only file that uses a web view (boundary gate).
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
