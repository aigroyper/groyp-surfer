import AppKit
import WebKit

/// Owns the shared content controller used by every tab: page scripts, their message
/// handlers, and the content-rule lists.
///
/// Page scripts installed here are the viewport metrics, link menu, selection quote,
/// paint signal, and the YouTube and Prime Video ad blockers. Parallax does not install
/// a password script and does not read or store logins. Filling from the clipboard is
/// `PasswordHelper`, on demand.
@MainActor
final class PageScriptHost: NSObject, WKScriptMessageHandler {
    /// Shared by every tab's configuration (popups inherit it from their opener), so
    /// turning a feature on or off applies to every page on its next load.
    let contentController = WKUserContentController()
    let settings: BrowserSettings
    /// Resolves a message's web view to its tab.
    var tabForWebView: ((WKWebView) -> BrowserTab?)?
    var post: ((Notice) -> Void)?
    let adBlockRules = AdBlockRules()
    let notifications = WebNotificationBridge()
    /// Skips a rebuild when the panel or another unrelated setting changes.
    private var appliedScriptKey = ""
    /// The general ad and tracker list installed now; its name changes with the site exceptions.
    private var appliedTrackerList = WebAdBlock.ruleIdentifier

    /// Calls `block` once the ad and tracker list for the current settings is in place.
    func whenAdRulesReady(_ block: @escaping () -> Void) {
        applySettings()
        adBlockRules.whenReady(appliedTrackerList, block)
    }

    init(settings: BrowserSettings) {
        self.settings = settings
        super.init()
        contentController.add(WeakHandler(self), contentWorld: .defaultClient, name: LinkContext.handlerName)
        contentController.add(WeakHandler(self), contentWorld: .defaultClient, name: SelectionQuote.handlerName)
        contentController.add(WeakHandler(self), contentWorld: .defaultClient, name: PagePaint.handlerName)
        contentController.add(WeakHandler(self), contentWorld: .defaultClient, name: PictureInPicture.handlerName)
        // The notification bridge's page shim is not installed, so its handler is not registered
        // either. A page-world handler with no shim would let any frame raise a permission sheet.
        applySettings()
    }

    /// Installs or removes page scripts to match the settings.
    func applySettings() {
        let key = [
            settings.blockYouTubeAds, settings.blockPrimeVideoAds, settings.blockRumbleAds, settings.blockTrackers,
            settings.sendGlobalPrivacyControl,
            settings.security.blockClipboardRead, settings.security.blockThirdPartyFrames,
            settings.security.rejectCookieBanners,
        ].map { $0 ? "1" : "0" }.joined() + "|" + settings.adBlockExceptions.joined(separator: ",")
        if key == appliedScriptKey { return }
        appliedScriptKey = key
        contentController.removeAllUserScripts()
        // Installed first, and always: page scripts read outerWidth during their own startup.
        contentController.addUserScript(ViewportMetrics.pageScript)
        contentController.addUserScript(LinkContext.pageScript)
        contentController.addUserScript(SelectionQuote.pageScript)
        contentController.addUserScript(PagePaint.pageScript)
        contentController.addUserScript(FocusedVideo.pageScript)
        contentController.addUserScript(PictureInPicture.pageScript)
        if settings.sendGlobalPrivacyControl {
            contentController.addUserScript(PrivacyControls.gpcScript)
        }
        if settings.security.blockClipboardRead {
            contentController.addUserScript(SecurityMeasures.clipboardScript)
        }
        if settings.security.rejectCookieBanners {
            contentController.addUserScript(CookieBanners.pageScript)
        }
        if settings.blockYouTubeAds {
            contentController.addUserScript(YouTubeAdBlock.pageScript)
        }
        if settings.blockPrimeVideoAds {
            contentController.addUserScript(PrimeVideoAdBlock.pageScript)
        }
        if settings.blockRumbleAds {
            contentController.addUserScript(RumbleAdBlock.pageScript)
        }
        adBlockRules.update(identifier: YouTubeAdBlock.ruleIdentifier,
                            json: settings.blockYouTubeAds ? YouTubeAdBlock.rulesJSON : nil,
                            controller: contentController)
        adBlockRules.update(identifier: PrimeVideoAdBlock.ruleIdentifier,
                            json: settings.blockPrimeVideoAds ? PrimeVideoAdBlock.rulesJSON : nil,
                            controller: contentController)
        adBlockRules.update(identifier: RumbleAdBlock.ruleIdentifier,
                            json: settings.blockRumbleAds ? RumbleAdBlock.rulesJSON : nil,
                            controller: contentController)
        let exceptions = settings.adBlockExceptions
        let trackerList = WebAdBlock.identifier(exceptions: exceptions)
        if trackerList != appliedTrackerList {
            adBlockRules.update(identifier: appliedTrackerList, json: nil, controller: contentController)
            appliedTrackerList = trackerList
        }
        adBlockRules.update(identifier: trackerList,
                            json: settings.blockTrackers
                                ? (exceptions.isEmpty ? WebAdBlock.rulesJSON : WebAdBlock.rulesJSON(exceptions: exceptions))
                                : nil,
                            controller: contentController)
        adBlockRules.update(identifier: SecurityMeasures.thirdPartyFrameRuleIdentifier,
                            json: settings.security.blockThirdPartyFrames ? SecurityMeasures.thirdPartyFrameRulesJSON : nil,
                            controller: contentController)
    }

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == LinkContext.handlerName {
            handleLink(message)
            return
        }
        if message.name == SelectionQuote.handlerName {
            handleQuote(message)
            return
        }
        if message.name == PictureInPicture.handlerName {
            guard let webView = message.webView, let tab = tabForWebView?(webView) else { return }
            let body = message.body as? [String: Any]
            if let active = body?["active"] as? Bool { tab.isPictureInPicture = active }
            if message.frameInfo.isMainFrame, let playing = body?["playing"] as? Bool { tab.isPlayingVideo = playing }
            return
        }
        if message.name == PagePaint.handlerName {
            guard message.frameInfo.isMainFrame, let webView = message.webView,
                  let tab = tabForWebView?(webView) else { return }
            tab.noteMainFramePainted()
        }
    }

    private func handleLink(_ message: WKScriptMessage) {
        guard let webView = message.webView,
              let body = message.body as? [String: Any],
              let tab = tabForWebView?(webView) else { return }
        if body["type"] as? String == "hover" {
            tab.setHoveredLink(LinkContext.hoverText(from: body))
            return
        }
        guard let hit = LinkContext.hit(from: body) else { return }
        // Read by the web view when WebKit opens its menu for this click.
        (webView as? ParallaxWebView)?.noteContextHit(hit, tab: tab)
    }

    private func handleQuote(_ message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame,
              let webView = message.webView,
              let tab = tabForWebView?(webView) else { return }
        let body = message.body as? [String: Any]
        tab.noteQuote((body?["text"] as? String) ?? "")
    }
}

/// WKUserContentController retains its handlers; this breaks the cycle.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(ucc, didReceive: message)
    }
}
