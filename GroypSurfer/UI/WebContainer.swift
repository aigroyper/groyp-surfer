import SwiftUI
import WebKit

/// Hosts the selected tab's WKWebView. Switching tabs swaps which web view is attached;
/// detached web views keep running (no reload, scroll position and media state intact).
struct WebContainer: NSViewRepresentable {
    let webView: WKWebView
    /// False while the new-tab page covers a loaded page, so that page can go idle.
    var attached: Bool = true

    func makeNSView(context: Context) -> WebHostView { WebHostView() }

    func updateNSView(_ view: WebHostView, context: Context) {
        if attached { view.attach(webView) }
        else { view.detach(webView) }
    }
}

/// Frame-based container between SwiftUI's Auto Layout and the WKWebView.
///
/// Element fullscreen (Spotify's player, Prime Video, YouTube, a `<video>`'s own
/// fullscreen) moves the WKWebView into a WebKit window and leaves a placeholder here.
/// WebKit only remembers constraints installed on the web view's immediate superview,
/// and it ignores autoresizing-mask constraints. SwiftUI constrains the representable
/// from further up. If the WKWebView itself is under those constraints, AppKit collapses
/// it to 0×0 inside the fullscreen window: the player stays a postage stamp, the site
/// thinks fullscreen failed, and the next click can't leave. WebKit bug 313802.
///
/// `fullscreenState` is still `.notInFullscreen` while WebKit is inside `removeFromSuperview`,
/// so a synchronous re-add here cancels entry. A web view that already lives in some other
/// view is left alone until fullscreen has actually ended.
final class WebHostView: NSView {
    private weak var current: WKWebView?
    private var fullscreenObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    /// Web views whose fullscreen just ended. The next attach may pull them out of
    /// WebKit's window if the placeholder restore did not land them back here.
    private var pullBack = Set<ObjectIdentifier>()
    private var restoreScheduled = Set<ObjectIdentifier>()
    /// The host each web view was last placed in. A tab dragged to another window takes its
    /// web view along; its old window must not pull it back when fullscreen state changes.
    private static let owners = NSMapTable<WKWebView, WebHostView>.weakToWeakObjects()

    private func ownedElsewhere(_ webView: WKWebView) -> Bool {
        guard let owner = Self.owners.object(forKey: webView) else { return false }
        return owner !== self
    }

    override var isFlipped: Bool { true }

    func attach(_ webView: WKWebView) {
        watch(webView)
        // Frame layout has to be in place before the fullscreen click, not after WebKit
        // has already reparented the view.
        useFrameLayout(webView)

        if webView.fullscreenState != .notInFullscreen {
            current = webView
            return
        }

        if current === webView {
            if webView.superview === self {
                pin(webView)
                pullBack.remove(ObjectIdentifier(webView))
                return
            }
            // Another pane of this window (a split view, or the assistant's backstage) took it, and
            // now it is shown here again. Fullscreen is ruled out above, so take it back at once.
            if let other = webView.superview as? WebHostView, other !== self {
                adopt(webView)
                return
            }
            let key = ObjectIdentifier(webView)
            // Nil superview: WebKit is between parents, or the restore never happened.
            // Another superview: only take the view back after fullscreen has ended.
            if webView.superview == nil || pullBack.contains(key) {
                scheduleRestore(webView)
            }
            return
        }

        if let current, current.superview === self {
            current.removeFromSuperview()
        }
        adopt(webView)
    }

    /// Take the web view out of the window. WebKit suspends a detached idle view.
    func detach(_ webView: WKWebView) {
        guard webView.fullscreenState == .notInFullscreen else { return }
        if webView.superview === self {
            webView.removeFromSuperview()
        }
        if current === webView { current = nil }
    }

    override func layout() {
        super.layout()
        autoresizesSubviews = true
        guard bounds.width > 1, bounds.height > 1 else { return }
        for subview in subviews {
            if let webView = subview as? WKWebView {
                guard webView.fullscreenState == .notInFullscreen else { continue }
                useFrameLayout(webView)
                if webView.frame != bounds { webView.frame = bounds }
                noteFrame(webView)
                continue
            }
            // WebKit's placeholder. Exit fullscreen copies this frame back onto the web view.
            subview.translatesAutoresizingMaskIntoConstraints = true
            subview.autoresizingMask = [.width, .height]
            if subview.frame != bounds { subview.frame = bounds }
        }
    }

    private func watch(_ webView: WKWebView) {
        let key = ObjectIdentifier(webView)
        guard fullscreenObservations[key] == nil else { return }
        fullscreenObservations[key] = webView.observe(\.fullscreenState, options: [.new]) { [weak self] webView, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.ownedElsewhere(webView) else { return }
                if webView.fullscreenState == .notInFullscreen {
                    self.pullBack.insert(ObjectIdentifier(webView))
                }
                self.attach(webView)
            }
        }
    }

    /// Next turn, so this does not run inside WebKit's `removeFromSuperview`.
    /// By then an in-progress enter has published `.enteringFullscreen`.
    private func scheduleRestore(_ webView: WKWebView) {
        let key = ObjectIdentifier(webView)
        guard restoreScheduled.insert(key).inserted else { return }
        DispatchQueue.main.async { [weak self, weak webView] in
            guard let self else { return }
            self.restoreScheduled.remove(key)
            guard let webView, !self.ownedElsewhere(webView) else { return }
            guard self.current === webView, webView.fullscreenState == .notInFullscreen else { return }
            guard webView.superview == nil || self.pullBack.contains(key) else { return }
            self.pullBack.remove(key)
            self.adopt(webView)
        }
    }

    private func adopt(_ webView: WKWebView) {
        let hadFocus = current.map { window?.firstResponder === $0 || ($0.window?.firstResponder as? NSView)?.isDescendant(of: $0) == true } ?? false
        useFrameLayout(webView)
        if webView.superview !== self {
            webView.removeFromSuperview()
            if bounds.width > 1, bounds.height > 1 {
                webView.frame = bounds
            }
            addSubview(webView)
            noteFrame(webView)
        } else {
            pin(webView)
        }
        current = webView
        Self.owners.setObject(self, forKey: webView)
        pullBack.remove(ObjectIdentifier(webView))
        if hadFocus { window?.makeFirstResponder(webView) }
    }

    /// Autoresizing layout, and no superview constraints for WebKit to replay in the fullscreen window.
    private func useFrameLayout(_ webView: WKWebView) {
        let pinned = constraints.filter {
            ($0.firstItem as AnyObject?) === webView || ($0.secondItem as AnyObject?) === webView
        }
        NSLayoutConstraint.deactivate(pinned)
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = [.width, .height]
    }

    private func pin(_ webView: WKWebView) {
        useFrameLayout(webView)
        guard bounds.width > 1, bounds.height > 1 else { return }
        if webView.frame != bounds { webView.frame = bounds }
        noteFrame(webView)
    }

    /// A page measured at 0×0 picks a mobile layout and then looks broken. Loads wait for this.
    private func noteFrame(_ webView: WKWebView) {
        guard bounds.width > 1, bounds.height > 1 else { return }
        (webView.navigationDelegate as? TabWebController)?.hostFrameDidChange()
    }
}
