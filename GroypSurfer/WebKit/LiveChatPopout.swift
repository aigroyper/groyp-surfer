import AppKit
import WebKit

/// Pops a live stream's chat out into its own small floating window that stays on top of every app
/// and desktop, like the picture-in-picture window, and can be moved and resized.
///
/// YouTube, Rumble, Kick and Twitch have their own pop-out chat pages. X broadcasts don't, so the window loads the broadcast page
/// and a page script keeps only the chat column on screen and the video silent and paused.
@MainActor
final class LiveChatPopout: NSObject, NSWindowDelegate {
    static let shared = LiveChatPopout()

    enum Source: Equatable {
        case youTube(videoID: String)
        case xBroadcast(URL)
        /// Rumble's chat pop-up is keyed by the numeric video id the page carries (`data-video-id`).
        case rumble(videoID: String)
        case kick(channel: String)
        case twitch(channel: String)

        var url: URL {
            switch self {
            case .youTube(let id):
                var parts = URLComponents(string: "https://www.youtube.com/live_chat")!
                parts.queryItems = [URLQueryItem(name: "is_popout", value: "1"), URLQueryItem(name: "v", value: id)]
                return parts.url!
            case .xBroadcast(let url): return url
            case .rumble(let id): return URL(string: "https://rumble.com/chat/popup/\(Self.pathSafe(id))")!
            case .kick(let channel): return URL(string: "https://kick.com/popout/\(Self.pathSafe(channel))/chat")!
            case .twitch(let channel): return URL(string: "https://www.twitch.tv/popout/\(Self.pathSafe(channel))/chat?popout=")!
            }
        }

        private static func pathSafe(_ text: String) -> String {
            text.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_."))) ?? text
        }
    }

    /// First path parts on Kick and Twitch that are site pages, not channels.
    private static let kickPages: Set<String> = [
        "browse", "categories", "category", "following", "search", "settings", "dashboard", "popout", "video",
        "videos", "clips", "terms-of-service", "privacy-policy", "community-guidelines", "dmca-policy", "subscriptions",
    ]
    private static let twitchPages: Set<String> = [
        "directory", "videos", "settings", "search", "downloads", "p", "popout", "subscriptions", "inventory", "wallet",
        "drops", "turbo", "prime", "jobs", "friends", "messages", "following", "store", "moderator", "u",
    ]

    private var panel: NSPanel?
    private var webView: WKWebView?
    private(set) var source: Source?
    /// The tab whose float opened this window, so its return closes it too.
    private(set) weak var openedWithFloat: BrowserTab?

    var isOpen: Bool { panel?.isVisible == true }
    /// For DEBUG automation: the chat window, to snapshot and probe.
    var debugPanel: NSPanel? { panel }
    var debugWebView: WKWebView? { webView }

    // MARK: Finding the chat

    /// The chat source for a page address, when the address alone says. YouTube watch pages are only
    /// candidates; `findSource` asks the page whether it has a live chat.
    static func candidate(for url: URL?) -> Source? {
        guard let url, let host = url.host?.lowercased() else { return nil }
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let path = url.path
        if site == "x.com" || site == "twitter.com" || site == "mobile.x.com" {
            let parts = path.split(separator: "/")
            if parts.count >= 3, parts[0] == "i", parts[1] == "broadcasts" {
                return .xBroadcast(URL(string: "https://x.com/i/broadcasts/\(parts[2])")!)
            }
            return nil
        }
        if site == "youtube.com" || site == "m.youtube.com" {
            if path == "/watch", let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "v" })?.value, !id.isEmpty {
                return .youTube(videoID: id)
            }
            let parts = path.split(separator: "/")
            if parts.count >= 2, parts[0] == "live", parts[1] != "chat" { return .youTube(videoID: String(parts[1])) }
            // A channel's /live address, or another page showing a stream: the page knows the video.
            return .youTube(videoID: "")
        }
        if site == "rumble.com" {
            // Video pages look like /v6abc12-title.html; the page holds the chat's numeric id.
            let first = path.split(separator: "/").first.map(String.init) ?? ""
            return first.hasPrefix("v") && first.hasSuffix(".html") ? .rumble(videoID: "") : nil
        }
        if site == "kick.com" {
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count == 1, let channel = parts.first, !kickPages.contains(channel.lowercased()) else { return nil }
            return .kick(channel: channel)
        }
        if site == "twitch.tv" || site == "m.twitch.tv" {
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count == 1, let channel = parts.first, !twitchPages.contains(channel.lowercased()) else { return nil }
            return .twitch(channel: channel)
        }
        if site == "youtu.be" {
            let id = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return id.isEmpty ? nil : .youTube(videoID: id)
        }
        return nil
    }

    /// Calls back with the tab's chat, or nil when the page has no live chat.
    static func findSource(in tab: BrowserTab, completion: @escaping (Source?) -> Void) {
        guard let source = candidate(for: tab.url ?? tab.displayURL) else { return completion(nil) }
        if case .rumble = source {
            // Only live streams (and their replays) have the chat column.
            let probe = """
            (() => {
              if (!document.querySelector("[data-js=media_page_chat_aside_chat], .media-page-chat-aside-chat")) return null;
              const el = document.querySelector("[data-video-id]");
              return el ? el.getAttribute("data-video-id") : null;
            })()
            """
            tab.webView.evaluateJavaScript(probe, in: nil, in: .defaultClient) { result in
                guard case .success(let value) = result, let id = value as? String, !id.isEmpty,
                      id.allSatisfy(\.isNumber) else { return completion(nil) }
                completion(.rumble(videoID: id))
            }
            return
        }
        guard case .youTube(let known) = source else { return completion(source) }
        // Only live streams and premieres (and their replays) carry a chat frame. The page also
        // names the video when the address doesn't (a channel's /live address).
        let probe = """
        (() => {
          if (!document.querySelector("ytd-live-chat-frame")) return null;
          const flexy = document.querySelector("ytd-watch-flexy[video-id]");
          if (flexy) return flexy.getAttribute("video-id");
          const canonical = document.querySelector("link[rel=canonical]");
          const match = canonical && /[?&]v=([^&]+)/.exec(canonical.href);
          return match ? match[1] : "";
        })()
        """
        tab.webView.evaluateJavaScript(probe, in: nil, in: .defaultClient) { result in
            guard case .success(let value) = result, let id = value as? String else { return completion(nil) }
            let videoID = id.isEmpty ? known : id
            completion(videoID.isEmpty ? nil : .youTube(videoID: videoID))
        }
    }

    // MARK: Window

    /// Opens (or moves) the chat window to `source`. `withFloat` marks it as opened with that tab's
    /// picture in picture, so it closes when the video goes back into the page.
    func open(_ source: Source, store: TabStore, withFloat tab: BrowserTab? = nil) {
        openedWithFloat = tab
        if self.source == source, let panel, panel.isVisible {
            panel.orderFrontRegardless()
            return
        }
        self.source = source
        let panel = self.panel ?? makePanel()
        self.panel = panel
        webView?.removeFromSuperview()
        let webView = makeWebView(store: store, source: source)
        panel.contentView?.addSubview(webView)
        self.webView = webView
        layoutWebView()
        webView.load(URLRequest(url: source.url))
        panel.title = "Live Chat"
        panel.orderFrontRegardless()
    }

    func close() {
        panel?.orderOut(nil)
        tearDown()
    }

    /// The tab's float ended by coming back to it: the chat that came out with it goes back too.
    func closeIfOpened(withFloat tab: BrowserTab) {
        if let opened = openedWithFloat, opened === tab { close() }
    }

    func windowWillClose(_ notification: Notification) { tearDown() }

    func windowDidResize(_ notification: Notification) { layoutWebView() }

    /// X only shows its chat column on a wide page. The web view is laid out wide, pinned to the
    /// window's right edge, and the chat column is drawn over its right-hand part, as wide as the window.
    private func layoutWebView() {
        guard let webView, let bounds = panel?.contentView?.bounds else { return }
        guard case .xBroadcast = source else {
            webView.frame = bounds
            webView.autoresizingMask = [.width, .height]
            return
        }
        let layoutWidth = max(Self.xLayoutWidth, bounds.width)
        webView.autoresizingMask = []
        webView.frame = NSRect(x: bounds.width - layoutWidth, y: 0, width: layoutWidth, height: bounds.height)
        webView.evaluateJavaScript("document.documentElement.style.setProperty('--px-chat-w', '\(Int(bounds.width))px')",
                                   in: nil, in: .defaultClient, completionHandler: nil)
    }

    /// Wide enough for X's broadcast page to keep the chat beside the video.
    static let xLayoutWidth: CGFloat = 1400

    private func tearDown() {
        webView?.stopLoading()
        webView?.removeFromSuperview()
        webView = nil
        source = nil
        openedWithFloat = nil
    }

    private func makePanel() -> NSPanel {
        let size = NSSize(width: 360, height: 560)
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(x: screen.maxX - size.width - 24, y: screen.minY + 24)
        let panel = NSPanel(contentRect: NSRect(origin: origin, size: size),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        // On every desktop and over full-screen apps, like the picture-in-picture window.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.minSize = NSSize(width: 260, height: 240)
        panel.delegate = self
        panel.setFrameAutosaveName("ParallaxLiveChat")
        return panel
    }

    private func makeWebView(store: TabStore, source: Source) -> WKWebView {
        let controller = WKUserContentController()
        if case .xBroadcast = source {
            controller.addUserScript(Self.xChatOnlyScript)
            let width = Int(panel?.contentView?.bounds.width ?? 360)
            controller.addUserScript(WKUserScript(
                source: "document.documentElement.style.setProperty('--px-chat-w', '\(width)px')",
                injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        }
        // Same profile data store, so the person is signed in and can post.
        let config = WebViewFactory.makeConfiguration(contentController: controller, dataStore: store.dataStore)
        // The chat window never plays the stream; the person watches it in the tab or the float.
        config.mediaTypesRequiringUserActionForPlayback = .all
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = false
        return webView
    }

    // MARK: X broadcast chat

    /// Keeps only the chat column of an X broadcast page on screen, filling the window, and keeps
    /// the page's own copy of the stream muted and paused. The column is the full-height ancestor of
    /// the "Send a message" box; X's class names change, so it is found by shape.
    static let xChatOnlySource = """
    (() => {
      const style = document.createElement("style");
      style.textContent = `
        [data-px-chat-only] { position: fixed !important; top: 0 !important; right: 0 !important; bottom: 0 !important;
          left: auto !important; width: var(--px-chat-w, 360px) !important;
          height: 100vh !important; max-width: none !important; min-width: 0 !important; z-index: 2147483647 !important;
          background: var(--px-chat-bg, #000) !important; }
        html, body { overflow: hidden !important; }
      `;
      const silence = () => {
        for (const v of document.querySelectorAll("video")) {
          v.muted = true;
          if (!v.paused) v.pause();
        }
      };
      const findColumn = () => {
        const box = document.querySelector("textarea[placeholder='Send a message'], textarea[aria-label='Send a message']")
          || Array.from(document.querySelectorAll("textarea")).find(t => t.getBoundingClientRect().width > 0);
        let node = box;
        while (node && node !== document.body) {
          const r = node.getBoundingClientRect();
          if (r.height >= innerHeight * 0.8 && r.width < innerWidth * 0.9) return node;
          node = node.parentElement;
        }
        return null;
      };
      const apply = () => {
        silence();
        if (document.querySelector("[data-px-chat-only]")) return;
        const column = findColumn();
        if (!column) return;
        const bg = getComputedStyle(document.body).backgroundColor;
        document.documentElement.style.setProperty("--px-chat-bg", bg && bg !== "rgba(0, 0, 0, 0)" ? bg : "#000");
        column.setAttribute("data-px-chat-only", "1");
      };
      const start = () => {
        (document.head || document.documentElement).appendChild(style);
        apply();
        new MutationObserver(apply).observe(document.documentElement, { childList: true, subtree: true });
        document.addEventListener("play", silence, true);
      };
      if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start, { once: true });
      else start();
    })();
    """

    static var xChatOnlyScript: WKUserScript {
        WKUserScript(source: xChatOnlySource, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)
    }
}
