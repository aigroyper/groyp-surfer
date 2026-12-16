import WebKit

/// Global Privacy Control and WebKit's cross-site tracking prevention.
@MainActor
enum PrivacyControls {
    /// `navigator.globalPrivacyControl === true` in every frame, before the page's own scripts.
    static let gpcScript = WKUserScript(source: """
        (() => {
          try {
            Object.defineProperty(Navigator.prototype, 'globalPrivacyControl', {
              get() { return true }, configurable: true, enumerable: true
            });
          } catch (e) {}
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)

    /// The header the browser adds to pages it loads itself (typed addresses, bookmarks, reloads
    /// of restored tabs). WebKit has no hook to add it to links a page follows, so the script
    /// signal is what sites see there.
    static let gpcHeader = "Sec-GPC"

    /// Turns Intelligent Tracking Prevention on or off for a profile's data store. It is what
    /// blocks third-party cookies in WebKit, so off also allows them (Safari's "Prevent cross-site
    /// tracking"). Returns false when this WebKit has no switch for it.
    @discardableResult
    static func setTrackingPrevention(_ on: Bool, for store: WKWebsiteDataStore) -> Bool {
        let selector = NSSelectorFromString("_setResourceLoadStatisticsEnabled:")
        guard store.responds(to: selector),
              let method = class_getInstanceMethod(object_getClass(store), selector) else { return false }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method_getImplementation(method), to: Setter.self)(store, selector, on)
        return true
    }

    /// Refuses every cookie in a profile's data store, first-party included (Chrome's "Block all
    /// cookies"). Cookies already stored stay until cleared. WebKit's own switch, macOS 14+.
    static func setBlocksAllCookies(_ block: Bool, for store: WKWebsiteDataStore) {
        store.httpCookieStore.setCookiePolicy(block ? .disallow : .allow, completionHandler: nil)
    }

    static func trackingPreventionIsOn(_ store: WKWebsiteDataStore) -> Bool? {
        let selector = NSSelectorFromString("_resourceLoadStatisticsEnabled")
        guard store.responds(to: selector),
              let method = class_getInstanceMethod(object_getClass(store), selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(method_getImplementation(method), to: Getter.self)(store, selector)
    }
}
