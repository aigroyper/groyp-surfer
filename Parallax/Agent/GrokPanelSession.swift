import WebKit

/// The collapsible Grok column. Its web view stays alive while the panel is collapsed,
/// so the conversation doesn't reload.
@MainActor
final class GrokPanelSession {
    let webView: WKWebView
    let controller: TabWebController

    init(host: TabHost) {
        controller = TabWebController(host: host)
        webView = WebViewFactory.makeWebView(configuration: host.makeWebViewConfiguration())
        webView.navigationDelegate = controller
        webView.uiDelegate = controller
    }

    func loadPrompt(_ prompt: String) {
        webView.load(URLRequest(url: GrokLink.promptURL(prompt)))
    }
}
