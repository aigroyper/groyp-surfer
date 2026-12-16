import AppKit
import Combine
import WebKit

/// Owns the shared content controller used by every tab: page scripts, their message
/// handlers, and the content-rule lists.
///
/// Page scripts installed here are the viewport metrics, link menu, selection quote,
/// paint signal, form edits (for Memory Saver), the password manager's form script (`PasswordForms`,
/// in its own content world), and the YouTube and Prime Video ad blockers.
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
    /// The profile's per-site choices. Sites with their own fingerprinting level go into the
    /// strict script. Set by the window that made this host.
    weak var siteSettings: SiteSettingsStore? {
        didSet { applySettings() }
    }
    /// Skips a rebuild when the panel or another unrelated setting changes.
    private var appliedScriptKey = ""
    /// The general ad and tracker list installed now; its name changes with the site exceptions.
    private var appliedTrackerList = WebAdBlock.ruleIdentifier
    /// The social widget list installed now; its name changes with the services and exceptions.
    private var appliedSocialList: String?
    /// The downloaded filter lists, shared by every profile.
    let filterLists: FilterListStore
    /// The filter-list settings last asked for, and how many digests of them are still being read.
    private var appliedFilterConfig: FilterListRules.Config?
    private var appliedFilterRevision = -1
    private var pendingFilterKeys = 0
    private var filterKeyWaiters: [() -> Void] = []
    private var revisionObserver: AnyCancellable?

    /// Calls `block` once the ad and tracker lists for the current settings are in place: the
    /// built-in list, the social list, and the downloaded filter lists if there are any.
    func whenAdRulesReady(_ block: @escaping () -> Void) {
        applySettings()
        let rules = adBlockRules
        let ready = { rules.whenIdle(block) }
        if pendingFilterKeys > 0 { filterKeyWaiters.append(ready) } else { ready() }
    }

    init(settings: BrowserSettings, filterLists: FilterListStore = .shared) {
        self.settings = settings
        self.filterLists = filterLists
        super.init()
        // New list files: rebuild the rule lists from them.
        revisionObserver = filterLists.$revision
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applySettings() }
        contentController.add(WeakHandler(self), contentWorld: .defaultClient, name: LinkContext.handlerName)
        contentController.add(WeakHandler(self), contentWorld: .defaultClient, name: SelectionQuote.handlerName)
        contentController.add(WeakHandler(self), contentWorld: .defaultClient, name: PagePaint.handlerName)
        contentController.add(WeakHandler(self), contentWorld: .defaultClient, name: PictureInPicture.handlerName)
        contentController.add(WeakHandler(self), contentWorld: .defaultClient, name: FormEdits.handlerName)
        // Only scripts in the password world can post here; the page's own world has no such handler.
        contentController.add(WeakHandler(self), contentWorld: PasswordForms.world, name: PasswordForms.handlerName)
        // The notification bridge's page shim is not installed, so its handler is not registered
        // either. A page-world handler with no shim would let any frame raise a permission sheet.
        applySettings()
    }

    deinit {
        let owner = ObjectIdentifier(self)
        let lists = filterLists
        Task { @MainActor in lists.release(owner) }
    }

    /// Installs or removes page scripts to match the settings.
    func applySettings() {
        let key = [
            settings.blockYouTubeAds, settings.blockPrimeVideoAds, settings.blockRumbleAds, settings.blockTrackers,
            settings.sendGlobalPrivacyControl,
            settings.security.blockClipboardRead, settings.security.blockThirdPartyFrames,
            settings.security.rejectCookieBanners,
            settings.cosmeticFiltering, settings.blockSocialGoogle, settings.blockSocialFacebook,
            settings.blockSocialTwitter, settings.blockSocialLinkedIn,
        ].map { $0 ? "1" : "0" }.joined() + "|" + settings.adBlockExceptions.joined(separator: ",")
            + "|" + settings.adBlockLevel.rawValue + "|" + (settings.enabledFilterLists?.joined(separator: ",") ?? "default")
            + "|\(filterLists.revision)"
            + "|" + strictKey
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
        contentController.addUserScript(FormEdits.pageScript)
        contentController.addUserScript(PasswordForms.pageScript)
        if settings.sendGlobalPrivacyControl {
            contentController.addUserScript(PrivacyControls.gpcScript)
        }
        // Strict fingerprinting, wherever it applies: the profile's level or a site's own.
        let overrides = siteSettings?.fingerprintingOverrides ?? [:]
        if settings.fingerprintingLevel == .strict || overrides.values.contains(.strict) {
            contentController.addUserScript(Fingerprinting.strictScript(defaultLevel: settings.fingerprintingLevel,
                                                                        sites: overrides))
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
        // The built-in list is the baseline until the downloaded filter lists are compiled.
        adBlockRules.update(identifier: trackerList,
                            json: settings.blockTrackers
                                ? (exceptions.isEmpty ? WebAdBlock.rulesJSON : WebAdBlock.rulesJSON(exceptions: exceptions))
                                : nil,
                            controller: contentController,
                            fallbackFor: FilterListRules.group)
        applySocialRules(exceptions: exceptions)
        applyFilterLists(exceptions: exceptions)
        adBlockRules.update(identifier: SecurityMeasures.thirdPartyFrameRuleIdentifier,
                            json: settings.security.blockThirdPartyFrames ? SecurityMeasures.thirdPartyFrameRulesJSON : nil,
                            controller: contentController)
    }

    /// Google, Facebook, X and LinkedIn widgets, each behind its own switch.
    private func applySocialRules(exceptions: [String]) {
        let services = settings.blockTrackers ? SocialBlocking.services(settings) : []
        let identifier = services.isEmpty ? nil : SocialBlocking.identifier(services, exceptions: exceptions)
        if let old = appliedSocialList, old != identifier {
            adBlockRules.update(identifier: old, json: nil, controller: contentController)
        }
        appliedSocialList = identifier
        if let identifier {
            adBlockRules.update(identifier: identifier, json: SocialBlocking.rulesJSON(services, exceptions: exceptions),
                                controller: contentController)
        }
    }

    /// The downloaded filter lists: asks for any missing ones, then installs the compiled
    /// lists for these settings, compiling them first if WebKit doesn't have them yet.
    private func applyFilterLists(exceptions: [String]) {
        let lists = FilterListCatalog.enabled(settings.enabledFilterLists)
        guard settings.blockTrackers, !lists.isEmpty else {
            filterLists.release(self)
            appliedFilterConfig = nil
            adBlockRules.updateGroup(FilterListRules.group, key: nil, controller: contentController, build: { [] })
            return
        }
        filterLists.want(lists.map(\.id), by: self)
        let config = FilterListRules.Config(
            lists: lists,
            options: FilterListConverter.Options(level: settings.adBlockLevel, cosmetic: settings.cosmeticFiltering),
            exceptions: exceptions)
        guard config != appliedFilterConfig || filterLists.revision != appliedFilterRevision else { return }
        appliedFilterConfig = config
        appliedFilterRevision = filterLists.revision
        let directory = filterLists.directory
        pendingFilterKeys += 1
        Task { @MainActor [weak self] in
            let key = await Task.detached(priority: .userInitiated) {
                FilterListRules.key(for: config, directory: directory)
            }.value
            guard let self else { return }
            self.pendingFilterKeys -= 1
            // A newer request replaces this one; its own answer installs.
            if config == self.appliedFilterConfig {
                let store = self.filterLists
                if key != nil, self.adBlockRules.groupInfo(FilterListRules.group) == nil { store.status = .preparing }
                self.adBlockRules.updateGroup(FilterListRules.group, key: key, controller: self.contentController, build: {
                    let built = try FilterListRules.build(config, directory: directory)
                    Task { @MainActor in store.noteRuleCounts(built.rulesPerList) }
                    return built.parts
                }, onReady: { result in
                    switch result {
                    case .success(let rules): store.status = .ready(rules: rules, lists: config.lists.count)
                    case .failure(let error): store.status = .failed(error.localizedDescription)
                    }
                })
            }
            if self.pendingFilterKeys == 0 {
                let waiting = self.filterKeyWaiters
                self.filterKeyWaiters = []
                waiting.forEach { $0() }
            }
        }
    }

    /// The profile's level and the sites with their own, so a change rebuilds the scripts.
    private var strictKey: String {
        let overrides = siteSettings?.fingerprintingOverrides ?? [:]
        return settings.fingerprintingLevel.rawValue + ":"
            + overrides.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.rawValue)" }.joined(separator: ",")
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
        if message.name == PasswordForms.handlerName {
            handlePasswords(message)
            return
        }
        if message.name == FormEdits.handlerName {
            guard message.frameInfo.isMainFrame, let webView = message.webView,
                  let tab = tabForWebView?(webView),
                  let edited = (message.body as? [String: Any])?["edited"] as? Bool else { return }
            tab.hasFormEdits = edited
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

    /// The password script's messages: only from its own world, and only when the origin the
    /// script claims is the origin WebKit reports for the sending frame (the main frame's, for a
    /// subframe). Anything else is dropped.
    private func handlePasswords(_ message: WKScriptMessage) {
        guard message.world.name == PasswordForms.worldName,
              let webView = message.webView, let tab = tabForWebView?(webView),
              let store = tab.controller.host as? TabStore,
              let (claimed, parsed) = PasswordForms.parse(message.body) else { return }
        let frameOrigin = PasswordForms.origin(of: message.frameInfo.securityOrigin)
        guard PasswordForms.accepts(claimed: claimed, frame: frameOrigin, isMainFrame: message.frameInfo.isMainFrame,
                                    page: LoginOrigin(url: webView.url)),
              let origin = frameOrigin else { return }
        store.handlePasswordMessage(parsed, origin: origin, frame: message.frameInfo, tab: tab)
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
