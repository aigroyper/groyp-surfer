import SwiftUI
import WebKit

/// Hosts the selected tab's WKWebView. Switching tabs swaps which web view is attached;
/// detached web views keep running (no reload, scroll position and media state intact).
struct WebContainer: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WebHostView { WebHostView() }

    func updateNSView(_ view: WebHostView, context: Context) {
        view.attach(webView)
    }
}

final class WebHostView: NSView {
    private weak var current: WKWebView?

    func attach(_ webView: WKWebView) {
        // Element fullscreen moves the web view into a WebKit window. Putting it
        // back into this host cancels fullscreen on the next SwiftUI update.
        if webView.fullscreenState != .notInFullscreen {
            current = webView
            return
        }
        guard current !== webView else { return }
        let hadFocus = current.map { window?.firstResponder === $0 || ($0.window?.firstResponder as? NSView)?.isDescendant(of: $0) == true } ?? false
        current?.removeFromSuperview()
        webView.frame = bounds
        webView.autoresizingMask = [.width, .height]
        addSubview(webView)
        current = webView
        if hadFocus { window?.makeFirstResponder(webView) }
    }

    override var isFlipped: Bool { true }
}
