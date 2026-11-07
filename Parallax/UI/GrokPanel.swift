import SwiftUI
import WebKit

/// Right-hand Grok column. Width animates to zero when collapsed; the web view stays mounted.
struct GrokPanel: View {
    @ObservedObject var store: TabStore

    private var open: Bool { store.settings.grokPanelOpen }

    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(Theme.stroke).frame(width: open ? 1 : 0)
            VStack(spacing: 0) {
                ConnectorBar()
                GrokWebHost(webView: store.grokPanel.webView)
            }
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

/// The https address Grok's Custom Connector needs. The token is part of the URL.
private struct ConnectorBar: View {
    @ObservedObject private var tunnel = TunnelLauncher.shared

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(tunnel.detail)
                    .font(.ui(10))
                    .foregroundStyle(Theme.textTertiary)
                Text(tunnel.url ?? "Waiting for the tunnel")
                    .font(.dataMono(10))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            ChromeButton(symbol: "doc.on.doc", help: "Copy connector URL", isEnabled: tunnel.url != nil, size: 24) {
                tunnel.copyURL()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.stroke).frame(height: 1) }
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
