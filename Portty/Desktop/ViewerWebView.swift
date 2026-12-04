import OSLog
import SwiftUI
import WebKit

/// The only production web view: the bundled desktop viewer page (PorttyViewer.html), loaded from app resources on an
/// app-owned origin that is never the Mac's (CONTEXT D-03, DESK-13). The page reaches the Mac only through the bridge
/// handler "portty"; signalling is native's and media is the page's own RTCPeerConnection (D-02, D-05).
@MainActor
final class ViewerWebHost: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate, WKUIDelegate {
    /// A reserved host (.invalid never resolves), so the page is not same-origin with any Mac.
    static let baseURL = URL(string: "https://viewer.portty.invalid/")!

    let webView: WKWebView
    private weak var model: DesktopSessionModel?
    /// Set before each load of the page; the one navigation it allows clears it.
    private var loadPending = false
    /// Secondary click and trackpad pinch, installed once on this host's view (it moves with it between containers).
    private var pointer: DesktopPointerLayer?
    /// The hardware keyboard's first responder, inside this host's view so it moves with it between containers (D-14).
    private(set) var keyCapture: DesktopKeyCaptureView?
    /// The soft keyboard's hidden responder, one per desktop so a container swap keeps it (DesktopKeyInputHost shows it).
    let keyInput: DesktopKeyInput

    private static let log = Logger(subsystem: "app.portty.mobile", category: "desktop")

    init(model: DesktopSessionModel) {
        self.model = model
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.allowsPictureInPictureMediaPlayback = false
        // Nothing from the page outlives the screen.
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: configuration)
        keyInput = DesktopKeyInput(model: model)
        super.init()
        // Retained strongly by the content controller: tearDown() removes it (RESEARCH Pitfall 15).
        configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "portty")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        #if DEBUG
        // T-01-14: a Release (TestFlight) build is not inspectable.
        webView.isInspectable = true
        #endif
        model.post = { [weak self] json in self?.deliver(json) }
        pointer = DesktopPointerLayer(view: webView, model: model)
        let capture = DesktopKeyCaptureView(keys: model.hardwareKeys)
        capture.webView = webView
        webView.addSubview(capture)
        keyCapture = capture
        model.claimKeys = { [weak capture] in capture?.claim() }
        model.setKeyboard = { [weak keyInput] up in keyInput?.show(up) }
        loadPage()
    }

    /// Ends the page and breaks the content controller's hold on this host. Call once, when the surface goes away.
    func tearDown() {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "portty", contentWorld: .page)
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }

    private func loadPage() {
        // Synchronized groups copy Portty/Resources flat into the .app, so the lookup is by name only.
        guard let url = Bundle.main.url(forResource: "PorttyViewer", withExtension: "html"),
              let html = try? String(contentsOf: url, encoding: .utf8)
        else { preconditionFailure("PorttyViewer.html is missing from the app bundle") }
        loadPending = true
        webView.loadHTMLString(html, baseURL: Self.baseURL)
    }

    /// Values go to the page as an argument, never spliced into script text.
    private func deliver(_ json: String) {
        webView.callAsyncJavaScript(
            "window.porttyBridge?.receive(json)", arguments: ["json": json], in: nil, in: .page, completionHandler: nil)
    }

    func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        // Untrusted input: main frame only, a string only, then the codec's whitelist (T-03-02).
        guard message.frameInfo.isMainFrame, let text = message.body as? String, let model else { return (nil, nil) }
        return (await model.handle(text), nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        // Only the page load itself; every other navigation is cancelled (T-03-03).
        guard loadPending, navigationAction.targetFrame?.isMainFrame == true, navigationAction.request.url == Self.baseURL else {
            return .cancel
        }
        loadPending = false
        return .allow
    }

    /// No long-press or secondary-click menu over the stage: the native pointer layer sends the right click.
    func webView(
        _ webView: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
        completionHandler: @escaping @MainActor (UIContextMenuConfiguration?) -> Void
    ) {
        completionHandler(nil)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // A dead content process leaves a white view; the reloaded page starts its own handshake (Pitfall 14).
        Self.log.info("viewer content process ended; reloading")
        model?.contentProcessTerminated()
        loadPage()
    }
}

/// Shows the window-owned host's web view. A container swap re-parents the same view with its page and peer connection
/// alive; WorkspaceModel tears the host down when the surface goes, never this view (CONTEXT D-01, RESEARCH Pitfall 3).
struct ViewerWebView: UIViewRepresentable {
    let web: ViewerWebHost

    func makeUIView(context: Context) -> WKWebView { web.webView }

    func updateUIView(_ web: WKWebView, context: Context) {}
}
