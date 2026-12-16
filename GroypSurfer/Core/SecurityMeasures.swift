import Foundation
import WebKit

/// Settings ▸ Security (and cookie banners in Settings ▸ Shields). Opt-in switches that trade site compatibility for a
/// smaller attack surface. Every switch is off by default. One set per profile.
struct SecurityMeasures: Codable, Equatable {
    /// Refuse every download: links, `download` attributes, blob/data files, hidden iframes,
    /// Save Link As, Save Image As, Save Page As, and resuming or retrying an old one.
    var blockDownloads = false
    /// New tabs and windows only after a click, even on sites allowed to open pop-ups.
    var blockPopups = false
    /// Frames from another site (ads, embeds, widgets) don't load.
    var blockThirdPartyFrames = false
    /// Pages can't open links in other apps (`zoommtg:`, `mailto:`, `steam:` and the like).
    var blockExternalApps = false
    /// Camera, microphone and location requests are denied without asking.
    var blockDeviceAccess = false
    /// No HTTP page loads, even when typed or allowed for a site. Local addresses still may.
    var httpsOnly = false
    /// Pages loaded over plain HTTP run without JavaScript.
    var noJavaScriptOnHTTP = false
    /// `navigator.clipboard.read()`/`readText()` and `execCommand('paste')` fail for pages.
    var blockClipboardRead = false
    /// WebKit's Lockdown Mode for pages: no JIT, WebAssembly, remote fonts and other risky features.
    var lockdownMode = false
    /// Cookie consent banners are answered with "reject" or "only necessary", and hidden when
    /// they offer no way to say no (`CookieBanners`).
    var rejectCookieBanners = false

    init() {}

    /// Missing keys keep their default, so adding a switch never resets the saved ones.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func flag(_ key: CodingKeys) -> Bool { (try? c.decodeIfPresent(Bool.self, forKey: key)) ?? false }
        blockDownloads = flag(.blockDownloads)
        blockPopups = flag(.blockPopups)
        blockThirdPartyFrames = flag(.blockThirdPartyFrames)
        blockExternalApps = flag(.blockExternalApps)
        blockDeviceAccess = flag(.blockDeviceAccess)
        httpsOnly = flag(.httpsOnly)
        noJavaScriptOnHTTP = flag(.noJavaScriptOnHTTP)
        blockClipboardRead = flag(.blockClipboardRead)
        lockdownMode = flag(.lockdownMode)
        rejectCookieBanners = flag(.rejectCookieBanners)
    }

    /// How many switches there are, for "2 of 10 measures on".
    static let count = 10

    /// How many switches are on.
    var enabledCount: Int {
        [blockDownloads, blockPopups, blockThirdPartyFrames, blockExternalApps, blockDeviceAccess,
         httpsOnly, noJavaScriptOnHTTP, blockClipboardRead, lockdownMode, rejectCookieBanners].filter { $0 }.count
    }

    /// Settings ▸ Security's switches: all but cookie banners, which are in Settings ▸ Shields.
    static let protectionCount = count - 1

    /// How many of Settings ▸ Security's switches are on.
    var protectionsOn: Int { enabledCount - (rejectCookieBanners ? 1 : 0) }

    /// Settings ▸ Security ▸ Turn All Off: every switch there, leaving cookie banners as they are.
    mutating func turnOffProtections() {
        let banners = rejectCookieBanners
        self = SecurityMeasures()
        rejectCookieBanners = banners
    }

    // MARK: Decisions

    /// A plain-HTTP address that isn't on this Mac or the local network.
    static func isInsecureRemote(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "http",
              let host = url.host?.lowercased(), !host.isEmpty else { return false }
        return !NavigationPolicy.allowsPlainHTTP(host)
    }

    /// HTTPS-only refuses a main-frame load that is still on plain HTTP after the upgrade.
    func refusesMainFrame(_ url: URL) -> Bool {
        httpsOnly && Self.isInsecureRemote(url)
    }

    /// Page JavaScript for a main-frame load.
    func allowsJavaScript(on url: URL?) -> Bool {
        !(noJavaScriptOnHTTP && Self.isInsecureRemote(url))
    }

    /// The navigation-response decision after this set's download rule. A response that
    /// would have become a download is cancelled instead.
    func filter(_ policy: WKNavigationResponsePolicy) -> WKNavigationResponsePolicy {
        blockDownloads && policy == .download ? .cancel : policy
    }

    // MARK: Page script and rules

    static let thirdPartyFrameRuleIdentifier = "parallax.security.thirdPartyFrames"

    /// Blocks every document loaded into a child frame from another site. WebKit decides
    /// "third-party" by registrable domain, so `cdn.example.com` inside `example.com` still loads.
    static let thirdPartyFrameRulesJSON: String = ContentRules.json([[
        "trigger": [
            "url-filter": ".*",
            "resource-type": ["document"],
            "load-type": ["third-party"],
            "load-context": ["child-frame"],
        ],
        "action": ["type": "block"],
    ]])

    /// Pages can't read the clipboard. Typing ⌘V into a field still pastes: that is the
    /// person pasting, not the page reading. Runs in every frame before the page's scripts.
    static let clipboardScript = WKUserScript(source: """
        (() => {
          try {
            const refuse = () => Promise.reject(new DOMException('Clipboard reading is turned off', 'NotAllowedError'));
            if (typeof Clipboard !== 'undefined') {
              for (const name of ['read', 'readText']) {
                Object.defineProperty(Clipboard.prototype, name, { value: refuse, configurable: false, writable: false });
              }
            }
            const exec = Document.prototype.execCommand;
            Object.defineProperty(Document.prototype, 'execCommand', {
              value: function (command, ...rest) {
                if (String(command).toLowerCase() === 'paste') return false;
                return exec.call(this, command, ...rest);
              },
              configurable: false, writable: false
            });
          } catch (e) {}
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
}

/// What a blocked attempt was, for the short message under the toolbar.
enum SecurityBlock: Equatable {
    case download(String?)
    case externalApp(String)
    case deviceAccess(String, site: String)
    case insecurePage(String)

    var text: String {
        switch self {
        case .download(let name):
            if let name, !name.isEmpty { return "Download blocked: \(name)" }
            return "Download blocked"
        case .externalApp(let scheme): return "Blocked a link to another app (\(scheme):)"
        case .deviceAccess(let what, let site): return "Blocked \(site) from using \(what)"
        case .insecurePage(let host): return "Blocked insecure HTTP page \(host)"
        }
    }

    var symbol: Lucide {
        switch self {
        case .download: .ban
        case .externalApp: .ban
        case .deviceAccess: .shieldAlert
        case .insecurePage: .lockOpen
        }
    }
}
