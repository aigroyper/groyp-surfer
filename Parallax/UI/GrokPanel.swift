import SwiftUI
import WebKit

/// Right-hand Grok column. Width animates to zero when collapsed; the web view stays mounted.
struct GrokPanel: View {
    @ObservedObject var store: TabStore

    private var open: Bool { store.settings.grokPanelOpen }

    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(Theme.stroke).frame(width: open ? 1 : 0)
            GrokWebHost(webView: store.grokPanel.webView)
                .frame(width: open ? 420 : 0)
                .clipped()
        }
        .frame(width: open ? 421 : 0)
        .animation(.easeOut(duration: 0.18), value: open)
        .onChange(of: open) { _, isOpen in
            if isOpen, store.grokPanel.webView.url == nil {
                store.grokPanel.webView.load(URLRequest(url: GrokLink.home))
            }
        }
    }
}

/// Attaches the panel's web view without going through the tab switcher host.
private struct GrokWebHost: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        webView.frame = view.bounds
        webView.autoresizingMask = [.width, .height]
        view.addSubview(webView)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if webView.superview !== nsView {
            webView.removeFromSuperview()
            webView.frame = nsView.bounds
            webView.autoresizingMask = [.width, .height]
            nsView.addSubview(webView)
        }
    }
}
