import XCTest
import WebKit
@testable import Parallax

/// Settings ▸ Advanced security measures ▸ Reject cookie banners.
@MainActor
final class CookieBannersTests: XCTestCase {
    private func makeSettings() -> BrowserSettings {
        BrowserSettings(defaults: UserDefaults(suiteName: "parallax.tests.cookies.\(UUID().uuidString)")!)
    }

    // MARK: Setting

    func testOffByDefaultAndCounted() throws {
        let settings = makeSettings()
        XCTAssertFalse(settings.security.rejectCookieBanners)
        settings.security.rejectCookieBanners = true
        XCTAssertEqual(settings.security.enabledCount, 1)
        XCTAssertEqual(SecurityMeasures.count, 10)
        let old = try JSONDecoder().decode(SecurityMeasures.self, from: Data(#"{"lockdownMode":true}"#.utf8))
        XCTAssertFalse(old.rejectCookieBanners, "settings saved before the switch existed keep it off")
    }

    func testScriptIsInstalledOnlyWhenOn() {
        let settings = makeSettings()
        let host = PageScriptHost(settings: settings)
        let source = CookieBanners.pageScript.source
        XCTAssertFalse(host.contentController.userScripts.map(\.source).contains(source))
        settings.security.rejectCookieBanners = true
        host.applySettings()
        XCTAssertTrue(host.contentController.userScripts.map(\.source).contains(source))
        settings.security.rejectCookieBanners = false
        host.applySettings()
        XCTAssertFalse(host.contentController.userScripts.map(\.source).contains(source))
    }

    func testRulesAreWellFormedAndNeverAccept() {
        XCTAssertGreaterThanOrEqual(CookieBanners.rules.count, 25)
        XCTAssertEqual(Set(CookieBanners.rules.map(\.name)).count, CookieBanners.rules.count)
        for rule in CookieBanners.rules {
            XCTAssertFalse(rule.reject.isEmpty, rule.name)
            for sel in rule.reject + rule.open + rule.save {
                XCTAssertFalse(sel.lowercased().contains("accept"), "\(rule.name) never presses accept: \(sel)")
            }
        }
        for phrase in CookieBanners.rejectPhrases where phrase.contains("accept") {
            XCTAssertTrue(phrase.hasPrefix("accept only") || phrase.hasPrefix("accept necessary")
                          || phrase.hasPrefix("accept essential") || phrase.contains("without accepting")
                          || phrase.contains("sans accepter") || phrase.contains("do not accept") || phrase.contains("dont accept") || phrase.contains("don’t accept"),
                          "only limited-consent phrases mention accept: \(phrase)")
        }
        XCTAssertFalse(CookieBanners.rejectPhrases.contains("accept all"))
        XCTAssertTrue(CookieBanners.hideCSS.contains("#onetrust-consent-sdk"))
    }

    // MARK: Pages

    /// Loads `body` with the script and returns what the page saw pressed after `wait` seconds.
    private func run(_ body: String, wait: Double = 0.8) async throws -> (pressed: [String], webView: WKWebView) {
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(CookieBanners.pageScript)
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1000, height: 700), configuration: config)
        let loaded = Loaded()
        webView.navigationDelegate = loaded
        webView.loadHTMLString("""
            <!doctype html><html><head><style>.fixed{position:fixed;bottom:0;left:0;right:0;background:#eee}</style></head>
            <body><script>window.pressed=[];document.addEventListener('click',e=>{const b=e.target.closest('[data-k]');if(b)pressed.push(b.dataset.k)},true)</script>
            <main><p>Article text.</p></main>\(body)</body></html>
            """, baseURL: URL(string: "https://news.example/"))
        await loaded.wait()
        try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        let pressed = try await webView.callAsyncJavaScript("return window.pressed", contentWorld: .page) as? [String] ?? []
        return (pressed, webView)
    }

    private func display(_ webView: WKWebView, _ selector: String) async throws -> String? {
        try await webView.callAsyncJavaScript(
            "const e=document.querySelector(sel);return e?getComputedStyle(e).display:null",
            arguments: ["sel": selector], contentWorld: .page) as? String
    }

    func testOneTrustRejectAllIsPressedAndBannerHidden() async throws {
        let (pressed, webView) = try await run("""
            <div id="onetrust-consent-sdk"><div id="onetrust-banner-sdk">We use cookies.
              <button id="onetrust-accept-btn-handler" data-k="accept">Accept All Cookies</button>
              <button id="onetrust-reject-all-handler" data-k="reject">Reject All</button></div></div>
            """)
        XCTAssertEqual(pressed, ["reject"])
        let shown = try await display(webView, "#onetrust-banner-sdk")
        XCTAssertEqual(shown, "none")
    }

    func testOneTrustWithoutRejectButtonUnchecksAndSaves() async throws {
        let (pressed, _) = try await run("""
            <div id="onetrust-consent-sdk"><div id="onetrust-banner-sdk">We use cookies.
              <button id="onetrust-accept-btn-handler" data-k="accept">Accept</button>
              <button id="onetrust-pc-btn-handler" data-k="settings">Cookie Settings</button></div>
              <div id="onetrust-pc-sdk"><input type="checkbox" id="perf" checked><input type="checkbox" disabled checked id="nec">
              <button class="save-preference-btn-handler" data-k="save">Confirm My Choices</button></div></div>
            <script>document.querySelector('.save-preference-btn-handler').addEventListener('click',()=>pressed.push('perf='+document.getElementById('perf').checked+',nec='+document.getElementById('nec').checked))</script>
            """)
        XCTAssertEqual(pressed, ["save", "perf=false,nec=true"])
    }

    func testBannerAddedLaterIsAnswered() async throws {
        let (pressed, _) = try await run("""
            <script>setTimeout(()=>{document.body.insertAdjacentHTML('beforeend',
              '<div id="didomi-host"><div id="didomi-notice"><button id="didomi-notice-agree-button" data-k="accept">Agree</button><button id="didomi-notice-disagree-button" data-k="reject">Disagree</button></div></div>')},300)</script>
            """, wait: 1.2)
        XCTAssertEqual(pressed, ["reject"])
    }

    func testGenericBannerByWording() async throws {
        let (pressed, _) = try await run("""
            <div class="fixed" id="privacy-bar">We use cookies to improve your experience.
              <button data-k="accept">Accept all</button><button data-k="reject">Only necessary</button></div>
            """)
        XCTAssertEqual(pressed, ["reject"])
    }

    func testGenericBannerInGerman() async throws {
        let (pressed, _) = try await run("""
            <div class="fixed" role="dialog">Wir verwenden Cookies.
              <button data-k="accept">Alle akzeptieren</button><a href="#" data-k="reject">Alle ablehnen</a></div>
            """)
        XCTAssertEqual(pressed, ["reject"])
    }

    func testAcceptOnlyBannerIsHiddenNotAccepted() async throws {
        let (pressed, webView) = try await run("""
            <style>body{overflow:hidden}</style>
            <div class="fixed" id="cookie-wall" style="top:0">This site uses cookies. <button data-k="accept">Got it</button></div>
            """)
        XCTAssertEqual(pressed, [])
        let shown = try await display(webView, "#cookie-wall")
        XCTAssertEqual(shown, "none")
        let overflow = try await webView.callAsyncJavaScript("return getComputedStyle(document.body).overflowY", contentWorld: .page) as? String
        XCTAssertEqual(overflow, "auto", "a full-page wall gives scrolling back")
    }

    func testOtherBoxesAreLeftAlone() async throws {
        let (pressed, webView) = try await run("""
            <header class="fixed" style="top:0" id="hdr"><nav><a href="/cookies" class="cookie-link" data-k="link">Cookie settings</a></nav>
              <button data-k="menu">OK</button></header>
            <div class="fixed" role="dialog" id="login">Sign in. We use cookies to keep you signed in.
              <input type="email"><button data-k="cancel">Close</button><button data-k="decline">Decline</button></div>
            <div class="fixed" id="cookie-strip" style="bottom:50px">Cookies help us. <button data-k="ok">OK</button>
              <a href="https://elsewhere.example/reject" data-k="away">Reject</a></div>
            """)
        XCTAssertFalse(pressed.contains("link"))
        XCTAssertFalse(pressed.contains("decline"), "a dialog with a form isn't a cookie banner")
        XCTAssertFalse(pressed.contains("away"), "a link to another page is never followed")
        XCTAssertFalse(pressed.contains("ok"))
        let header = try await display(webView, "#hdr")
        let login = try await display(webView, "#login")
        XCTAssertEqual(header, "block")
        XCTAssertEqual(login, "block")
    }

    func testPageCannotSeeTheScript() async throws {
        let (_, webView) = try await run("")
        let seen = try await webView.callAsyncJavaScript("return typeof window.__parallaxConsent", contentWorld: .page) as? String
        XCTAssertEqual(seen, "undefined")
        let own = try await webView.callAsyncJavaScript("return typeof window.__parallaxConsent", contentWorld: .defaultClient) as? String
        XCTAssertEqual(own, "object")
    }
}

/// Resumes when the first main-frame load finishes.
@MainActor
private final class Loaded: NSObject, WKNavigationDelegate {
    private var done = false
    private var waiter: CheckedContinuation<Void, Never>?

    func wait() async {
        if done { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        done = true
        waiter?.resume()
        waiter = nil
    }
}
