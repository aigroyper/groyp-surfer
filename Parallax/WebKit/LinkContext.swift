import AppKit
import WebKit

/// Right-click on a link: open in a new tab, open in a new window, or copy the address.
/// The listener runs in the isolated world, so the page cannot post a fake address.
enum LinkContext {
    static let handlerName = "parallaxLink"
    static let pageSource = """
    (() => {
      if (window.__pxLink) return;
      window.__pxLink = true;
      document.addEventListener("contextmenu", (event) => {
        const node = event.target && event.target.closest ? event.target.closest("a[href]") : null;
        if (!node) return;
        const href = node.href || "";
        if (!/^https?:/i.test(href)) return;
        event.preventDefault();
        try { webkit.messageHandlers.parallaxLink.postMessage({type:"link", href: href}); } catch (e) {}
      }, true);
    })();
    """

    static var pageScript: WKUserScript {
        WKUserScript(source: pageSource, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)
    }

    @MainActor
    static func present(url: URL, from opener: BrowserTab, host: TabHost?) {
        let menu = NSMenu()
        let tab = NSMenuItem(title: "Open Link in New Tab", action: #selector(LinkMenuActions.openTab(_:)), keyEquivalent: "")
        let window = NSMenuItem(title: "Open Link in New Window", action: #selector(LinkMenuActions.openWindow(_:)), keyEquivalent: "")
        let copy = NSMenuItem(title: "Copy Link", action: #selector(LinkMenuActions.copyLink(_:)), keyEquivalent: "")
        let actions = LinkMenuActions(url: url, opener: opener, host: host)
        for item in [tab, window, copy] {
            item.target = actions
        }
        menu.items = [tab, window, copy]
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        _ = actions
    }
}

@MainActor
private final class LinkMenuActions: NSObject {
    let url: URL
    let opener: BrowserTab
    weak var host: TabHost?

    init(url: URL, opener: BrowserTab, host: TabHost?) {
        self.url = url
        self.opener = opener
        self.host = host
    }

    @objc func openTab(_ sender: Any?) {
        host?.openInNewTab(url, from: opener, select: false)
    }

    @objc func openWindow(_ sender: Any?) { host?.openInNewWindow(url) }

    @objc func copyLink(_ sender: Any?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }
}
