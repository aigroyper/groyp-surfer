import AppKit
import Combine
import SwiftUI
import WebKit

/// A column in the browser window, beside the page like the assistant column, that shows one website
/// (grok.com unless Settings names another). Summoned with its toolbar button or a shortcut that works
/// while one of the app's windows is in front (⌥Space by default). It uses the default profile's
/// website data, so the person is signed in as in a tab and the site's own features (chats, voice
/// mode) all work. Nothing goes through an API.
///
/// There is one panel page for the whole app. It moves to whichever window summons it, and Esc
/// hides the column without unloading it, so a chat (or a voice chat) carries on. Links to other
/// sites open in a tab; the site's own pages and sign-in pages stay in the panel.
@MainActor
final class SidePanel: NSObject, ObservableObject, WKUIDelegate, WKNavigationDelegate, NSWindowDelegate {
    static let shared = SidePanel()

    let prefs: SidePanelPrefs

    /// The window showing the card, or nil when it is hidden.
    private(set) weak var shownIn: TabStore? { willSet { objectWillChange.send() } }
    /// The page the panel shows, for the saved-pages menu.
    @Published private(set) var pageURL: URL?
    @Published private(set) var pageTitle = ""
    /// The window's current page when the card was summoned, for "Add to chat".
    @Published private(set) var context: OverlayPageContext?
    /// Bumped to ask the card's host to focus the page once it is in the window.
    @Published private(set) var focusRequest = 0

    private(set) var webView: WKWebView?
    /// Whose website data the web view uses. A different default profile rebuilds it.
    private var profile: BrowserProfile?
    private var keyMonitor: Any?
    private var observations: [NSKeyValueObservation] = []
    /// Off while Settings records a new shortcut, so pressing the old one records it.
    private var paused = false
    private var siteChange: AnyCancellable?
    /// Sign-in windows the panel's page opened, kept until they close.
    private var popups: [NSWindow] = []

    init(prefs: SidePanelPrefs = .shared) {
        self.prefs = prefs
        super.init()
        // A new website in Settings loads in the panel right away (if it has been opened).
        siteChange = prefs.$siteURL.dropFirst().removeDuplicates().sink { [weak self] url in
            self?.webView?.load(URLRequest(url: url))
        }
    }

    func isShown(in store: TabStore) -> Bool { shownIn === store }

    // MARK: Shortcut

    /// Watches key presses in the app's windows for the shortcut, and for Esc and ⌘W while the card has focus.
    func start() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handle(event) ? nil : event
        }
    }

    func pauseHotKey(_ pause: Bool) { paused = pause }

    private func handle(_ event: NSEvent) -> Bool {
        guard let window = event.window else { return false }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if prefs.enabled, !paused,
           let key = OverlayHotKey.from(keyCode: event.keyCode, flags: mods, characters: event.charactersIgnoringModifiers),
           key.keyCode == prefs.hotKey.keyCode, key.modifiers == prefs.hotKey.modifiers,
           let store = Self.store(for: window) {
            toggle(in: store)
            return true
        }
        // Esc and ⌘W hide the card while its page has focus. ⌘W would otherwise close the tab behind it.
        guard let store = shownIn, store.window === window, hasFocus(in: window) else { return false }
        if event.keyCode == 53, mods.isEmpty {
            hide()
            return true
        }
        if mods == .command, event.charactersIgnoringModifiers == "w" {
            hide()
            return true
        }
        if mods == .command, event.charactersIgnoringModifiers == "r" {
            reload()
            return true
        }
        return false
    }

    private func hasFocus(in window: NSWindow) -> Bool {
        guard let webView, let responder = window.firstResponder as? NSView else { return false }
        return responder === webView || responder.isDescendant(of: webView)
    }

    /// The browser window a key press landed in, following a popup to its window.
    private static func store(for window: NSWindow) -> TabStore? {
        let stores = AppModel.current?.stores ?? []
        var w: NSWindow? = window
        for _ in 0..<4 {
            guard let current = w else { break }
            if let store = stores.first(where: { $0.window === current }) { return store }
            w = current.parent ?? current.sheetParent
        }
        return nil
    }

    // MARK: Showing and hiding

    /// Shows the card in `store`'s window, or hides it when it is already there.
    func toggle(in store: TabStore?) {
        guard let store = store ?? AppModel.current?.keyStore else { return }
        if shownIn === store { hide() } else { show(in: store) }
    }

    func show(in store: TabStore) {
        // The panel's site connects without Tor and would be handed the page's address.
        guard !store.isTor else { TorWindow.noteUnavailable("The side panel", in: store); return }
        captureContext(from: store)
        ensureWebView()
        shownIn = store
        focusRequest += 1
    }

    /// Hides the card. The page stays loaded, so the chat is where it was next time.
    func hide() {
        guard let store = shownIn else { return }
        shownIn = nil
        // Typing goes back to the page behind.
        if let window = store.window, let page = store.selectedTab?.webView, page.window === window {
            window.makeFirstResponder(page)
        }
    }

    func open(_ url: URL) {
        ensureWebView()
        webView?.load(URLRequest(url: url))
    }

    /// The site's own address: a new chat on a chat site.
    func goHome() { open(prefs.siteURL) }

    func reload() { webView?.reload() }

    /// Opens what the overlay shows in a tab of this window.
    func openInTab() {
        guard let url = webView?.url ?? pageURL else { return }
        let store = shownIn
        hide()
        openInBrowser(url, store: store)
    }

    func saveCurrent() {
        guard let url = pageURL else { return }
        if prefs.save(url: url, title: pageTitle) != nil { flash("Saved to the side panel's list.") }
    }

    func showSettings() {
        let store = shownIn
        hide()
        store?.showSettings(.general)
    }

    // MARK: Web view

    /// The web view in the default profile's session. Made once and kept while hidden.
    private func ensureWebView() {
        let wanted = AppModel.current?.profiles.defaultProfile ?? .personal
        if webView != nil, profile == wanted { return }
        observations = []
        webView?.stopLoading()
        webView?.removeFromSuperview()
        profile = wanted
        let config = WebViewFactory.makeConfiguration(dataStore: wanted.makeDataStore())
        // Keep running while hidden, so a voice chat or a long answer carries on.
        config.preferences.inactiveSchedulingPolicy = .none
        let webView = WebViewFactory.makeWebView(configuration: config)
        webView.uiDelegate = self
        webView.navigationDelegate = self
        observations = [
            webView.observe(\.url, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated {
                    self?.pageURL = view.url
                    self?.prefs.remember(view.url)
                }
            },
            webView.observe(\.title, options: [.initial, .new]) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.pageTitle = view.title ?? "" }
            },
        ]
        self.webView = webView
        webView.load(URLRequest(url: prefs.startURL))
    }

    // MARK: The window's page

    /// Notes the window's page and its highlighted text when the card comes up.
    private func captureContext(from store: TabStore) {
        guard let tab = store.selectedTab, let url = tab.url,
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              !prefs.isOnSite(url) else {
            context = nil
            return
        }
        context = OverlayPageContext(title: tab.title, url: url, selection: "")
        tab.webView.evaluateJavaScript("String(window.getSelection ? window.getSelection() : '')",
                                       in: nil, in: .defaultClient) { [weak self] result in
            guard case .success(let value) = result, let text = value as? String,
                  self?.context?.url == url else { return }
            self?.context?.selection = String(text.prefix(8000))
        }
    }

    enum Addition { case link, selection }

    /// Types `store`'s current page link (or its highlighted text) into the panel page's message box, without sending it.
    func add(_ addition: Addition, from store: TabStore) {
        guard !store.isTor else { TorWindow.noteUnavailable("The side panel", in: store); return }
        captureContext(from: store)
        guard let context else { return }
        let text: String
        switch addition {
        case .link: text = context.linkText
        case .selection:
            guard let quoted = context.selectionText else { return }
            text = quoted
        }
        guard let webView else { return }
        webView.window?.makeFirstResponder(webView)
        webView.callAsyncJavaScript(Self.insertSource, arguments: ["text": text], in: nil, in: .page) { [weak self] result in
            if case .success(let value) = result, (value as? Bool) == true { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            self?.flash("Couldn’t find a message box in the side panel. The link is on the clipboard: press ⌘V.", error: true)
        }
    }

    /// Finds the visible message box nearest the bottom (a textarea or a rich editor), puts the caret at
    /// its end and inserts the text the way typing would, so the site's own editor sees it.
    static let insertSource = """
    const boxes = Array.from(document.querySelectorAll("textarea, [contenteditable='true'], [contenteditable='']"))
      .filter(el => { const r = el.getBoundingClientRect(); return r.width > 40 && r.height > 8 && !el.disabled && !el.readOnly; })
      .sort((a, b) => b.getBoundingClientRect().bottom - a.getBoundingClientRect().bottom);
    const box = boxes[0];
    if (!box) return false;
    box.focus();
    if (box.tagName === "TEXTAREA") {
      const end = box.value.length;
      box.setSelectionRange(end, end);
      const lead = box.value.trim() ? "\\n\\n" : "";
      if (!document.execCommand("insertText", false, lead + text)) {
        const set = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, "value").set;
        set.call(box, box.value + lead + text);
        box.dispatchEvent(new Event("input", { bubbles: true }));
      }
      return true;
    }
    const range = document.createRange();
    range.selectNodeContents(box);
    range.collapse(false);
    const sel = window.getSelection();
    sel.removeAllRanges();
    sel.addRange(range);
    if (box.textContent.trim()) document.execCommand("insertParagraph");
    const lines = text.split("\\n");
    lines.forEach((line, i) => {
      if (i > 0) document.execCommand("insertParagraph");
      if (line) document.execCommand("insertText", false, line);
    });
    return box.textContent.includes(lines.find(l => l.trim()) || "");
    """

    /// A short notice at the bottom of the window showing the column (it has no header of its own).
    func flash(_ text: String, error: Bool = false) {
        let store = shownIn ?? AppModel.current?.keyStore
        store?.post(Notice(text: text, symbol: error ? .triangleAlert : .info, kind: error ? .error : .info))
    }

    /// A new tab in the window showing the card (or the key window), never a private one.
    private func openInBrowser(_ url: URL, store: TabStore? = nil) {
        guard let app = AppModel.current else { return }
        let target = [store ?? shownIn, app.keyStore].compactMap { $0 }.first { !$0.profile.isPrivate }
            ?? app.stores.first { $0.profile == app.profiles.defaultProfile }
        if let target { target.newTab(url: url) } else { app.openWindow(profile: app.profiles.defaultProfile, url: url) }
    }

    // MARK: WKUIDelegate

    /// Voice modes need the microphone. The panel's own site gets it without a prompt here (that is
    /// what the panel is for), unless Settings blocks camera and microphone. The camera and other sites are refused.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let blocked = blocksDeviceAccess
        let decision = Self.captureDecision(host: origin.host, protocol: origin.protocol, type: type, blocked: blocked,
                                            site: prefs.siteURL)
        if decision == .deny {
            flash(blocked && type != .camera
                  ? "Microphone blocked: Settings ▸ Advanced security measures blocks camera and microphone."
                  : "Only \(prefs.siteLabel) may use the microphone here, and nothing may use the camera.", error: true)
        }
        decisionHandler(decision)
    }

    nonisolated static func captureDecision(host: String, protocol scheme: String, type: WKMediaCaptureType,
                                            blocked: Bool, site: URL) -> WKPermissionDecision {
        guard !blocked, scheme == "https", type == .microphone,
              SidePanelSite.isOnSite(URL(string: "https://\(host)/"), site: site) else { return .deny }
        return .grant
    }

    private var blocksDeviceAccess: Bool {
        guard let app = AppModel.current else { return false }
        return app.context(for: profile ?? app.profiles.defaultProfile).settings.security.blockDeviceAccess
    }

    /// Links that open a new window go to a tab; the card stays on the chat. A sign-in popup (Google,
    /// Apple, a site's own `accounts.` page) gets a small window instead, tied to the page that opened
    /// it, so the sign-in can hand its result back.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let url = navigationAction.request.url
        let sized = windowFeatures.width != nil || windowFeatures.height != nil
        switch SidePanelSite.placement(forPopupTo: url.flatMap { $0.absoluteString == "about:blank" ? nil : $0 }, sized: sized) {
        case .window:
            return openSignInWindow(configuration: configuration, features: windowFeatures, url: url, from: webView)
        case .tab:
            if let url { openInBrowser(url) }
            return nil
        case .refuse:
            return nil
        }
    }

    /// A small window for a sign-in popup, in front of the window showing the panel.
    private func openSignInWindow(configuration: WKWebViewConfiguration, features: WKWindowFeatures, url: URL?,
                                  from opener: WKWebView) -> WKWebView {
        let popup = WebViewFactory.makeWebView(configuration: configuration)
        popup.uiDelegate = self
        popup.navigationDelegate = self
        let width = CGFloat(features.width?.doubleValue ?? 500), height = CGFloat(features.height?.doubleValue ?? 640)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: max(360, width), height: max(420, height)),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = url?.host() ?? "Sign in"
        window.contentView = popup
        if let parent = opener.window {
            let frame = parent.frame
            window.setFrameOrigin(NSPoint(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2))
        } else {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        window.delegate = self
        popups.append(window)
        return popup
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        (window.contentView as? WKWebView)?.stopLoading()
        popups.removeAll { $0 === window }
    }

    /// The sign-in page called `window.close()`.
    func webViewDidClose(_ webView: WKWebView) {
        guard webView !== self.webView, let window = popups.first(where: { $0.contentView === webView }) else { return }
        window.close()
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        guard let window = webView.window else { completionHandler(); return }
        alert.beginSheetModal(for: window) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        guard let window = webView.window else { completionHandler(false); return }
        alert.beginSheetModal(for: window) { completionHandler($0 == .alertFirstButtonReturn) }
    }

    // MARK: WKNavigationDelegate

    /// ⌘-click and downloads open in a tab (where Downloads takes files). The panel's site and sign-in
    /// pages stay here; a click on a link to another site opens it in a tab. Sign-in windows keep
    /// whatever they load.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, url.scheme?.hasPrefix("http") == true else {
            return decisionHandler(.allow)
        }
        let isLink = navigationAction.navigationType == .linkActivated
        if navigationAction.shouldPerformDownload || (isLink && navigationAction.modifierFlags.contains(.command)) {
            openInBrowser(url)
            return decisionHandler(.cancel)
        }
        if webView === self.webView, isLink, navigationAction.targetFrame?.isMainFrame == true,
           SidePanelSite.placement(forLinkTo: url, site: prefs.siteURL) == .tab {
            openInBrowser(url)
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if !navigationResponse.canShowMIMEType, navigationResponse.isForMainFrame,
           let url = navigationResponse.response.url {
            openInBrowser(url)
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }
}

// MARK: - Column

/// The side panel's column: a card docked at the window's right edge, beside the assistant column when that is
/// open, laid out like it (same gaps, theme corners, a draggable left edge). When the window is too
/// narrow to keep the page `BrowserWindowView.minimumPageWidth` wide, it floats over the page instead.
struct SidePanelColumn: View {
    @Environment(\.theme) private var theme
    @ObservedObject var overlay: SidePanel
    @ObservedObject var prefs: SidePanelPrefs
    let open: Bool
    /// The width the column has to live in; a narrow window shrinks the card to fit.
    var available: CGFloat = .infinity

    static let inset: CGFloat = Theme.frameInset
    private static let grabOverlap: CGFloat = 6

    /// The card plus its gaps, for docking.
    static func outerWidth(_ prefs: SidePanelPrefs) -> CGFloat { CGFloat(prefs.columnWidth) + inset * 2 }

    private var cardWidth: CGFloat { max(0, min(CGFloat(prefs.columnWidth), available - Self.inset * 2)) }
    private var outerWidth: CGFloat { cardWidth + Self.inset * 2 }

    @State private var edgeHovered = false
    @State private var edgeDragging = false

    var body: some View {
        card
            .padding(Self.inset)
            .frame(width: outerWidth, alignment: .top)
            .fixedSize(horizontal: true, vertical: false)
            .frame(width: open ? outerWidth : 0, alignment: .trailing)
            .clipped()
            .overlay(alignment: .leading) { if open { resizeHandle } }
            .allowsHitTesting(open)
            .animation(.easeOut(duration: 0.18), value: open)
    }

    private var card: some View {
        // Just the page, no header: the toolbar's side panel button (and its right-click menu) runs it.
        Group {
            if open {
                OverlayWebHost(overlay: overlay, focusRequest: overlay.focusRequest)
            } else {
                theme.chrome
            }
        }
        .frame(width: cardWidth)
        .background(theme.chrome)
        .clipShape(theme.panelShape)
        .overlay(theme.panelShape.strokeBorder(edgeDragging ? theme.strokeStrong : theme.stroke)
            .allowsHitTesting(false))
    }

    /// The gap left of the card: drag to resize (saved), double-click for the default width.
    private var resizeHandle: some View {
        DividerHandle(
            onHover: { edgeHovered = $0 },
            onDrag: { delta in
                edgeDragging = true
                let range = SidePanelPrefs.columnWidths
                prefs.columnWidth = min(max(prefs.columnWidth - Double(delta), range.lowerBound), range.upperBound)
            },
            onEnd: { edgeDragging = false },
            onDoubleClick: { prefs.columnWidth = SidePanelPrefs.defaultColumnWidth }
        )
        .frame(width: Self.inset + Self.grabOverlap)
        .padding(.vertical, Self.inset)
        .overlay(alignment: .leading) {
            Capsule()
                .fill(edgeDragging ? theme.accentInk : theme.textSecondary.opacity(0.55))
                .frame(width: 4, height: 36)
                .offset(x: (Self.inset - 4) / 2)
                .opacity(edgeHovered || edgeDragging ? 1 : 0)
                .animation(.easeOut(duration: 0.12), value: edgeHovered || edgeDragging)
                .allowsHitTesting(false)
        }
        .accessibilityElement()
        .accessibilityLabel("Side panel edge")
        .accessibilityHint("Drag to resize the side panel. Double-click for the default width.")
    }
}

/// Puts the overlay's one web view into this column. Opening it in another window moves the page with it.
private struct OverlayWebHost: NSViewRepresentable {
    let overlay: SidePanel
    let focusRequest: Int

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ container: NSView, context: Context) {
        guard let webView = overlay.webView else { return }
        if webView.superview !== container {
            webView.removeFromSuperview()
            webView.frame = container.bounds
            webView.autoresizingMask = [.width, .height]
            container.addSubview(webView)
        }
        if context.coordinator.focused != focusRequest {
            context.coordinator.focused = focusRequest
            DispatchQueue.main.async { webView.window?.makeFirstResponder(webView) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator { var focused = -1 }
}
