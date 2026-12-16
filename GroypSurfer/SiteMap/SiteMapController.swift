import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Drives one window's Site Map panel: the pages of the site in the selected tab, as a folder tree.
/// A port of the Chromium build's side panel (its `sitemap_ui.cc` and `assistant/sitemap`).
///
/// The page (SiteMap/Web) comes from the app bundle through the `groyp-sitemap:` scheme, in a web
/// view with no website data. It reaches the network only by asking this controller, which keeps it
/// to the tab's site with `SiteMapFetcher`. Messages, as in the Chromium build:
///
///     page → Groyp Surfer   chrome.send(name, args)   (SiteMapBridge.js posts them to "siteMap")
///       ready  []              the page is up: Groyp Surfer sends the selected tab
///       links  [id]            the selected tab's links, every frame (read in an isolated world)
///       fetch  [id, url]       GET without cookies; only the site in the tab
///       open   [url, how]      how: "current" | "tab" | "background"
///       close  []              hide the panel
///       copy   [text]          (Groyp Surfer only) put text on the pasteboard
///     Groyp Surfer → page
///       pxSiteMap.tab({url, title, loading})
///       pxSiteMap.reply(id, value)
///
/// One per window, made the first time the panel opens. Closing the panel keeps the page and what it
/// found, as the Chromium build does; the selected tab is only followed while the panel is open, so a
/// closed panel never reads sitemaps of the sites the person goes on to visit.
@MainActor
final class SiteMapController: NSObject, ObservableObject {
    static let scheme = "groyp-sitemap"
    static let handlerName = "siteMap"
    static let pageURL = URL(string: "\(scheme)://panel/SiteMap.html")!
    /// The world the link reader runs in: the page's own scripts can't see or change it.
    static let linksWorld = WKContentWorld.world(name: "groyp.sitemap")
    /// Frames read per `links` request; the Chromium build reads every frame, which a page full of ads
    /// can make hundreds.
    static let maxFrames = 40

    /// The panel is open in its window (it may still be hidden while Settings is on screen).
    @Published private(set) var isOpen = false

    private(set) weak var store: TabStore?
    private(set) var webView: WKWebView?
    private let fetcher: SiteMapFetcher
    private var ready = false
    private var tabWatch: [AnyCancellable] = []
    private var selectionWatch: AnyCancellable?
    private var pushQueued = false
    private var lastTab: [String: AnyHashable] = [:]
    private var theme: (vars: [String: String], faces: String, scheme: String)?
    private var themeKey = ""

    init(store: TabStore) {
        self.store = store
        // Each request asks for the window's session when it starts, so a Tor window's panel can't
        // use a session chosen before the window became one.
        fetcher = SiteMapFetcher(session: { [weak store] in SiteMapNetwork.urlSession(for: store) })
        super.init()
    }

    // MARK: One per window

    private static var controllers: [ObjectIdentifier: SiteMapController] = [:]

    /// The window's controller, made on first use.
    static func controller(for store: TabStore) -> SiteMapController {
        if let existing = existing(for: store) { return existing }
        let controller = SiteMapController(store: store)
        controllers[ObjectIdentifier(store)] = controller
        return controller
    }

    /// The window's controller if the panel was ever opened there.
    static func existing(for store: TabStore) -> SiteMapController? {
        // Drop panels of closed windows; an identifier can come back for a new window.
        controllers = controllers.filter { $0.value.store != nil }
        guard let controller = controllers[ObjectIdentifier(store)], controller.store === store else { return nil }
        return controller
    }

    // MARK: Showing and hiding

    func toggle() { isOpen ? close() : open() }

    func open() {
        guard !isOpen else { return }
        store?.objectWillChange.send()
        isOpen = true
        ensureWebView()
        watchSelection()
        pushTab(force: true)
    }

    /// Hides the panel. The page stays loaded with what it found.
    func close() {
        guard isOpen else { return }
        store?.objectWillChange.send()
        isOpen = false
        selectionWatch = nil
        tabWatch = []
        // Typing goes back to the page if it was in the panel.
        if let webView, let window = webView.window, let responder = window.firstResponder as? NSView,
           responder === webView || responder.isDescendant(of: webView),
           let page = store?.selectedTab?.webView, page.window === window {
            window.makeFirstResponder(page)
        }
    }

    // MARK: Web view

    private func ensureWebView() {
        guard webView == nil else { return }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.suppressesIncrementalRendering = true
        config.setURLSchemeHandler(SiteMapSchemeHandler(), forURLScheme: Self.scheme)
        let content = WKUserContentController()
        content.add(SiteMapMessageHandler(self), contentWorld: .page, name: Self.handlerName)
        config.userContentController = content
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        #if DEBUG
        if #available(macOS 13.3, *) { webView.isInspectable = true }
        #endif
        self.webView = webView
        webView.load(URLRequest(url: Self.pageURL))
    }

    // MARK: The selected tab

    /// The tab Site Map is about: the window's selected tab.
    private var targetTab: BrowserTab? { store?.selectedTab }

    /// The selected tab's web address, or nil when it shows no website (start page, Settings and the like).
    var pageURL: URL? {
        guard let tab = targetTab, !tab.isStartPage, tab.internalPage == nil,
              let url = tab.url, SiteMapNetwork.isWeb(url) else { return nil }
        return url
    }

    /// What `pxSiteMap.tab` gets. An empty address tells the page there is no website to map.
    var tabMessage: [String: AnyHashable] {
        guard let url = pageURL, let tab = targetTab else { return ["url": "", "title": "", "loading": false] }
        return ["url": url.absoluteString, "title": tab.title, "loading": tab.isLoading]
    }

    private func watchSelection() {
        guard let store else { return }
        selectionWatch = store.$selectedID
            .removeDuplicates()
            .sink { [weak self] _ in
                // @Published sends before the value changes: look once the selection has moved.
                DispatchQueue.main.async { self?.watchTab() }
            }
        watchTab()
    }

    private func watchTab() {
        guard isOpen, let tab = targetTab else {
            tabWatch = []
            pushTab()
            return
        }
        let changed: () -> Void = { [weak self] in self?.pushTab() }
        tabWatch = [
            tab.$url.removeDuplicates().sink { _ in changed() },
            tab.$title.removeDuplicates().sink { _ in changed() },
            tab.$isLoading.removeDuplicates().sink { _ in changed() },
            tab.$internalPage.sink { _ in changed() },
        ]
        pushTab()
    }

    /// Sends the selected tab to the page once the current change has landed, and only when it differs.
    private func pushTab(force: Bool = false) {
        if force { lastTab = [:] }
        guard !pushQueued else { return }
        pushQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pushQueued = false
            guard self.isOpen, self.ready else { return }
            let message = self.tabMessage
            guard message != self.lastTab else { return }
            self.lastTab = message
            self.call("pxSiteMap.tab(t)", ["t": message.mapValues { $0.base }])
        }
    }

    // MARK: Theme

    /// Passes the window's theme to the page as the --px-* variables SiteMap.css reads.
    func applyTheme(_ tokens: ThemeTokens, dark: Bool) {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        webView?.appearance = appearance
        var vars: [String: String] = [:]
        let resolve = {
            let hex: (ColorRole) -> String = { Self.css(tokens.nsColor($0)) }
            let accent = tokens.nsColor(.accent).usingColorSpace(.sRGB) ?? .black
            let lum = 0.2126 * accent.redComponent + 0.7152 * accent.greenComponent + 0.0722 * accent.blueComponent
            vars = [
                "bg": hex(.chrome), "fg": hex(.text), "muted": hex(.textSecondary), "hover": hex(.surfaceHover),
                "raised": hex(.surfaceRaised), "stroke": hex(.stroke), "accent": hex(.accent),
                "on-accent": lum > 0.55 ? "#000000" : "#ffffff", "danger": hex(.danger),
            ]
        }
        if let appearance { appearance.performAsCurrentDrawingAppearance(resolve) } else { resolve() }
        let body = Self.font(tokens.spec.fonts.body, slot: "Body")
        let mono = Self.font(tokens.spec.fonts.mono, slot: "Mono")
        vars["radius-control"] = "\(Int(tokens.radius.control))px"
        vars["font"] = body.family
        vars["mono"] = mono.family
        vars["size"] = "\(Int((13 * tokens.spec.fonts.scale).rounded()))px"
        let faces = [body.face, mono.face].compactMap { $0 }.joined(separator: "\n")
        let scheme = dark ? "dark" : "light"
        let key = vars.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ";") + faces + scheme
        guard key != themeKey else { return }
        themeKey = key
        theme = (vars, faces, scheme)
        sendTheme()
    }

    private func sendTheme() {
        guard ready, let theme else { return }
        call("pxSiteMapTheme(vars, faces, scheme)", ["vars": theme.vars, "faces": theme.faces, "scheme": theme.scheme])
    }

    /// CSS for a theme font. Bundled faces are served by the scheme handler: the page's process
    /// can't see fonts the app registered for itself.
    private static func font(_ font: FontChoice, slot: String) -> (family: String, face: String?) {
        switch font {
        case .bundled(let name):
            guard let file = SiteMapSchemeHandler.fontFiles[name] else { return ("-apple-system", nil) }
            let family = "PX \(slot)"
            return ("\"\(family)\"", "@font-face{font-family:\"\(family)\";src:url(\"\(scheme)://panel/\(file)\");font-weight:300 800;}")
        case .family(let family): return ("\"\(family.replacingOccurrences(of: "\"", with: ""))\"", nil)
        case .system: return ("-apple-system", nil)
        case .systemRounded: return ("ui-rounded", nil)
        case .systemSerif: return ("ui-serif, \"New York\", Georgia", nil)
        case .systemMono: return ("ui-monospace", nil)
        }
    }

    private static func css(_ color: NSColor) -> String {
        guard let c = color.usingColorSpace(.sRGB) else { return "#000000" }
        let r = Int((c.redComponent * 255).rounded()), g = Int((c.greenComponent * 255).rounded()),
            b = Int((c.blueComponent * 255).rounded())
        if c.alphaComponent < 0.999 { return String(format: "rgba(%d,%d,%d,%.3f)", r, g, b, c.alphaComponent) }
        return String(format: "#%02x%02x%02x", r, g, b)
    }

    // MARK: Messages from the page

    fileprivate func received(_ name: String, _ args: [Any]) {
        switch name {
        case "ready":
            ready = true
            sendTheme()
            pushTab(force: true)
        case "links":
            guard let id = Self.int(args.first) else { return }
            Task {
                let answers = await self.readLinks()
                self.reply(id, answers)
            }
        case "fetch":
            guard args.count >= 2, let id = Self.int(args[0]), let address = args[1] as? String else { return }
            let page = pageURL
            Task {
                let result = await self.fetcher.fetch(address, page: page)
                self.reply(id, result.message)
            }
        case "open":
            guard args.count >= 2, let address = args[0] as? String, let how = args[1] as? String,
                  let url = URL(string: address), SiteMapNetwork.isWeb(url) else { return }
            open(url, how: how)
        case "close":
            close()
        case "copy":
            guard let text = args.first as? String else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        default:
            break
        }
    }

    private static func int(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        if let n = value as? Double, n.rounded() == n { return Int(n) }
        return nil
    }

    private func reply(_ id: Int, _ value: Any) {
        guard ready else { return }
        call("pxSiteMap.reply(id, value)", ["id": id, "value": value])
    }

    private func call(_ body: String, _ arguments: [String: Any]) {
        webView?.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page, completionHandler: nil)
    }

    /// Opens a page of the map: in the selected tab, or a new tab in front or behind.
    private func open(_ url: URL, how: String) {
        guard let store else { return }
        let tab = store.selectedTab
        switch how {
        case "tab", "background":
            if let tab {
                store.openInNewTab(url, from: tab, select: how == "tab")
            } else {
                _ = store.newTab(url: url, select: how == "tab")
            }
        default:
            if let tab, tab.internalPage == nil {
                tab.load(url, fromNewTab: false)
            } else {
                _ = store.newTab(url: url)
            }
        }
    }

    // MARK: Links

    /// Runs in each frame of the selected tab, in `linksWorld`. Answers JSON: [[url, text], ...].
    /// The Chromium build's script, unchanged.
    static let linksScript = """
    (() => {
      const out = [];
      const seen = new Set();
      const add = (href, text) => {
        if (!href || out.length >= 5000) return;
        let url;
        try { url = new URL(href, document.baseURI); } catch (e) { return; }
        if (url.protocol !== 'http:' && url.protocol !== 'https:') return;
        url.hash = '';
        if (seen.has(url.href)) return;
        seen.add(url.href);
        out.push([url.href, (text || '').replace(/\\s+/g, ' ').trim().slice(0, 120)]);
      };
      const walk = (root) => {
        for (const a of root.querySelectorAll('a[href], area[href]')) {
          add(a.getAttribute('href'),
              a.innerText || a.getAttribute('aria-label') || a.title || '');
        }
        for (const l of root.querySelectorAll(
            'link[rel~="canonical"][href], link[rel~="alternate"][href], ' +
            'link[rel~="next"][href], link[rel~="prev"][href]')) {
          add(l.getAttribute('href'), '');
        }
        for (const el of root.querySelectorAll('*')) {
          if (el.shadowRoot) walk(el.shadowRoot);
        }
      };
      walk(document);
      return JSON.stringify(out);
    })()
    """

    /// Every frame's answer. WebKit lists frames through `_frames:` (see AgentFrames); without it,
    /// only the top frame is read.
    private func readLinks() async -> [String] {
        guard pageURL != nil, let webView = targetTab?.webView else { return [] }
        var frames: [WKFrameInfo?] = []
        if let root = await AgentFrames.frameTree(webView) {
            var stack = [root]
            while let node = stack.popLast(), frames.count < Self.maxFrames {
                frames.append(node.info)
                stack.append(contentsOf: node.children.reversed())
            }
        }
        if frames.isEmpty { frames = [nil] }
        var answers: [String] = []
        for frame in frames {
            if let json = try? await webView.evaluateJavaScript(Self.linksScript, in: frame, contentWorld: Self.linksWorld) as? String {
                answers.append(json)
            }
        }
        return answers
    }
}

extension SiteMapController: WKNavigationDelegate, WKUIDelegate {
    /// Only the panel's own files load here; its rows open pages through `open`, never in the panel.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url, url.scheme == Self.scheme else { return .cancel }
        return .allow
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        fetcher.cancelAll()
        webView.load(URLRequest(url: Self.pageURL))
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        nil
    }
}

/// Keeps WebKit's strong reference to the message handler from holding the controller alive.
private final class SiteMapMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: SiteMapController?
    init(_ target: SiteMapController) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let name = body["name"] as? String else { return }
        let args = body["args"] as? [Any] ?? []
        MainActor.assumeIsolated { target?.received(name, args) }
    }
}

/// Serves the panel's own files, and the theme's bundled fonts, from the app bundle. Nothing else.
final class SiteMapSchemeHandler: NSObject, WKURLSchemeHandler {
    static let files: Set<String> = [
        "SiteMap.html", "SiteMap.css", "SiteMapBridge.js", "SiteMapParse.js", "SiteMapApp.js",
    ]
    static let fontFiles = [
        Typeface.openSans: "OpenSans-Variable.ttf", Typeface.aldrich: "Aldrich-Regular.ttf",
        Typeface.geistMono: "GeistMono-Variable.ttf",
    ]

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, url.host() == "panel" else { return Self.fail(task) }
        let name = url.lastPathComponent
        guard Self.files.contains(name) || Self.fontFiles.values.contains(name) else { return Self.fail(task) }
        let ns = name as NSString
        guard let file = Bundle(for: SiteMapSchemeHandler.self).url(forResource: ns.deletingPathExtension,
                                                                    withExtension: ns.pathExtension),
              let data = try? Data(contentsOf: file) else { return Self.fail(task) }
        let type: String
        switch ns.pathExtension {
        case "html": type = "text/html; charset=utf-8"
        case "js": type = "text/javascript; charset=utf-8"
        case "css": type = "text/css; charset=utf-8"
        default: type = UTType(filenameExtension: ns.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": type, "Content-Length": "\(data.count)",
                                                      "Cache-Control": "no-store"])!
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    private static func fail(_ task: WKURLSchemeTask) {
        task.didFailWithError(URLError(.fileDoesNotExist))
    }
}

/// Hosts a panel's web view in SwiftUI, and keeps the page on the window's theme.
struct SiteMapWebHost: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let controller: SiteMapController

    var body: some View {
        SiteMapWebContainer(controller: controller)
            .onAppear { controller.applyTheme(theme, dark: colorScheme == .dark) }
            .onChange(of: theme) { _, new in controller.applyTheme(new, dark: colorScheme == .dark) }
            .onChange(of: colorScheme) { _, new in controller.applyTheme(theme, dark: new == .dark) }
    }
}

private struct SiteMapWebContainer: NSViewRepresentable {
    let controller: SiteMapController

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ container: NSView, context: Context) {
        guard let webView = controller.webView, webView.superview !== container else { return }
        webView.removeFromSuperview()
        webView.frame = container.bounds
        webView.autoresizingMask = [.width, .height]
        container.addSubview(webView)
    }
}
