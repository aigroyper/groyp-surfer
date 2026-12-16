import XCTest
import Carbon.HIToolbox
import WebKit
@testable import GroypSurfer

@MainActor
final class SidePanelTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "grok.overlay.tests.\(UUID().uuidString)")!
    }

    func testDefaultsAreOptionSpaceGrokAndAButton() {
        let prefs = SidePanelPrefs(defaults: freshDefaults())
        XCTAssertTrue(prefs.enabled)
        XCTAssertTrue(prefs.showButton)
        XCTAssertEqual(prefs.hotKey, .standard)
        XCTAssertEqual(prefs.hotKey.label, "⌥Space")
        XCTAssertEqual(prefs.siteURL, URL(string: "https://grok.com/"))
        XCTAssertEqual(prefs.siteLabel, "grok.com")
        XCTAssertEqual(prefs.startURL, GrokLink.home)
    }

    /// Someone who used the Grok panel before it could show another site keeps grok.com, its last
    /// chat, its saved pages and its button: none of that was stored under a new key.
    func testExistingGrokSetupCarriesOver() {
        let defaults = freshDefaults()
        let chat = URL(string: "https://grok.com/c/abc123")!
        defaults.set(false, forKey: "grokOverlay.enabled")
        defaults.set(chat, forKey: "grokOverlay.lastURL")
        let saved = SidePanelPage(id: "1", name: "Planner", url: chat)
        defaults.set(try! JSONEncoder().encode([saved]), forKey: "grokOverlay.bots")
        let prefs = SidePanelPrefs(defaults: defaults)
        XCTAssertEqual(prefs.siteLabel, "grok.com")
        XCTAssertTrue(prefs.showButton)
        XCTAssertFalse(prefs.enabled)
        XCTAssertEqual(prefs.startURL, chat)
        XCTAssertEqual(prefs.siteBots, [saved])
    }

    func testSettingTheSiteValidatesPersistsAndForgetsTheOldPage() {
        let defaults = freshDefaults()
        let prefs = SidePanelPrefs(defaults: defaults)
        prefs.remember(URL(string: "https://grok.com/c/abc123")!)
        XCTAssertFalse(prefs.setSite("javascript:alert(1)"))
        XCTAssertFalse(prefs.setSite("ftp://example.com"))
        XCTAssertFalse(prefs.setSite("not a site"))
        XCTAssertEqual(prefs.siteLabel, "grok.com", "a refused address changes nothing")

        XCTAssertTrue(prefs.setSite("chatgpt.com"))
        XCTAssertEqual(prefs.siteURL, URL(string: "https://chatgpt.com/"))
        XCTAssertEqual(prefs.siteLabel, "chatgpt.com")
        XCTAssertEqual(prefs.startURL, prefs.siteURL, "a new site opens at its own address, not the old chat")
        prefs.remember(URL(string: "https://grok.com/c/other")!)
        XCTAssertEqual(prefs.startURL, prefs.siteURL, "pages of another site are not remembered")
        prefs.remember(URL(string: "https://chatgpt.com/c/42")!)

        let reloaded = SidePanelPrefs(defaults: defaults)
        XCTAssertEqual(reloaded.siteURL, URL(string: "https://chatgpt.com/"))
        XCTAssertEqual(reloaded.startURL, URL(string: "https://chatgpt.com/c/42"))
    }

    /// The button follows the setting, and the setting is kept.
    func testButtonSettingHidesTheButton() {
        let defaults = freshDefaults()
        let prefs = SidePanelPrefs(defaults: defaults)
        prefs.showButton = false
        XCTAssertFalse(SidePanelPrefs(defaults: defaults).showButton)
        prefs.showButton = true
        XCTAssertTrue(SidePanelPrefs(defaults: defaults).showButton)
    }

    func testButtonLabelIsTheRegistrableDomain() {
        let cases: [(String, String)] = [
            ("https://grok.com/c/abc?x=1", "grok.com"),
            ("https://www.grok.com/", "grok.com"),
            ("https://chat.openai.com", "openai.com"),
            ("https://news.bbc.co.uk/sport", "bbc.co.uk"),
            ("https://www.abc.net.au/news", "abc.net.au"),
            ("https://a.b.example.co.jp/", "example.co.jp"),
            ("https://claude.ai/new", "claude.ai"),
            ("https://gemini.google.com/app", "google.com"),
            ("https://www.perplexity.ai/search?q=x", "perplexity.ai"),
            ("http://127.0.0.1:8080/v1", "127.0.0.1"),
            ("http://localhost:3000/chat", "localhost"),
            ("http://[::1]:8080/", "::1"),
            ("https://co.uk/", "co.uk"),
        ]
        for (address, label) in cases {
            XCTAssertEqual(SidePanelSite.label(for: URL(string: address)!), label, address)
        }
        XCTAssertEqual(SidePanelSite.label(for: URL(string: "https://Shop.Example.COM./x")!), "example.com")
        XCTAssertEqual(SidePanelSite.label(for: URL(string: "https://me.github.io/app")!), "me.github.io", "shared hosting stays per person")
    }

    func testTypedAddressesBecomeSiteURLs() {
        XCTAssertEqual(SidePanelSite.url(from: " chatgpt.com ")?.absoluteString, "https://chatgpt.com/")
        XCTAssertEqual(SidePanelSite.url(from: "https://Chat.OpenAI.com")?.absoluteString, "https://chat.openai.com/")
        XCTAssertEqual(SidePanelSite.url(from: "http://localhost:3000")?.absoluteString, "http://localhost:3000/")
        XCTAssertEqual(SidePanelSite.url(from: "localhost:3000")?.absoluteString, "https://localhost:3000/")
        XCTAssertEqual(SidePanelSite.url(from: "example.com:8443/app")?.absoluteString, "https://example.com:8443/app")
        XCTAssertNotNil(SidePanelSite.url(from: "http://192.168.1.20:8080"))
        for bad in ["", "   ", "grok", "javascript:alert(1)", "mailto:a@b.com", "file:///etc/passwd",
                    "ftp://example.com", "data:text/html,hi", "two words.com", "https://"] {
            XCTAssertNil(SidePanelSite.url(from: bad), bad)
        }
    }

    func testLinksStayOnTheSiteAndSignInOthersOpenInATab() {
        let grok = URL(string: "https://grok.com/")!
        func place(_ address: String, _ site: URL = grok) -> SidePanelSite.Placement {
            SidePanelSite.placement(forLinkTo: URL(string: address)!, site: site)
        }
        XCTAssertEqual(place("https://grok.com/c/abc"), .panel)
        XCTAssertEqual(place("https://assets.grok.com/x"), .panel)
        XCTAssertEqual(place("https://accounts.x.ai/sign-in?redirect=grok-com"), .panel, "Grok's own sign-in")
        XCTAssertEqual(place("https://accounts.google.com/o/oauth2/v2/auth?client_id=1"), .panel)
        XCTAssertEqual(place("https://appleid.apple.com/auth/authorize"), .panel)
        XCTAssertEqual(place("https://x.com/i/oauth2/authorize?x=1"), .panel)
        XCTAssertEqual(place("https://x.com/elonmusk"), .tab)
        XCTAssertEqual(place("https://en.wikipedia.org/wiki/Grok"), .tab)
        XCTAssertEqual(place("https://notgrok.com/"), .tab)

        let chatgpt = URL(string: "https://chatgpt.com/")!
        XCTAssertEqual(place("https://chatgpt.com/c/1", chatgpt), .panel)
        XCTAssertEqual(place("https://auth.openai.com/log-in", chatgpt), .panel)
        XCTAssertEqual(place("https://grok.com/", chatgpt), .tab)

        let local = URL(string: "http://localhost:3000/")!
        XCTAssertEqual(place("http://localhost:3000/chat", local), .panel)
        XCTAssertEqual(place("http://localhost:4000/", local), .tab)
    }

    func testPopupsForSignInGetAWindowOthersATab() {
        XCTAssertEqual(SidePanelSite.placement(forPopupTo: URL(string: "https://accounts.google.com/gsi/select"), sized: true), .window)
        XCTAssertEqual(SidePanelSite.placement(forPopupTo: URL(string: "https://example.com/article"), sized: false), .tab)
        XCTAssertEqual(SidePanelSite.placement(forPopupTo: nil, sized: true), .window, "a blank sized popup loads its sign-in page next")
        XCTAssertEqual(SidePanelSite.placement(forPopupTo: nil, sized: false), .refuse)
    }

    func testRemembersOnlyGrokPagesAndPersists() {
        let defaults = freshDefaults()
        let prefs = SidePanelPrefs(defaults: defaults)
        let chat = URL(string: "https://grok.com/c/abc123")!
        prefs.remember(chat)
        prefs.remember(URL(string: "https://accounts.x.ai/sign-in")!)
        XCTAssertEqual(prefs.startURL, chat)
        XCTAssertEqual(SidePanelPrefs(defaults: defaults).startURL, chat)
    }

    func testSavedBotsPersistAndMatchLoosely() {
        let defaults = freshDefaults()
        let prefs = SidePanelPrefs(defaults: defaults)
        let url = URL(string: "https://grok.com/c/abc123")!
        let bot = prefs.save(url: url, title: "Trip planner - Grok")
        XCTAssertEqual(bot?.name, "Trip planner")
        XCTAssertNil(prefs.save(url: URL(string: "https://example.com/")!, title: "Nope"))
        // The same page again does not add a second entry.
        prefs.save(url: URL(string: "https://GROK.com/c/abc123/#top")!, title: "Again")
        XCTAssertEqual(prefs.bots.count, 1)
        XCTAssertEqual(prefs.bot(for: URL(string: "https://grok.com/c/abc123/")!)?.id, bot?.id)

        prefs.rename(bot!, to: "  Planner ")
        let reloaded = SidePanelPrefs(defaults: defaults)
        XCTAssertEqual(reloaded.bots.map(\.name), ["Planner"])
        reloaded.remove(reloaded.bots[0])
        XCTAssertTrue(SidePanelPrefs(defaults: defaults).bots.isEmpty)
    }

    func testBotNameFallsBackWhenTitleIsJustGrok() {
        XCTAssertEqual(SidePanelPage.cleanName("Grok", url: URL(string: "https://grok.com/project/xyz")!), "Grok project")
        XCTAssertEqual(SidePanelPage.cleanName("", url: GrokLink.home), "Grok")
        XCTAssertEqual(SidePanelPage.cleanName("Trip | Perplexity", url: URL(string: "https://www.perplexity.ai/search/1")!), "Trip")
        XCTAssertEqual(SidePanelPage.cleanName("A - B", url: URL(string: "https://chatgpt.com/c/1")!), "A - B")
    }

    func testHotKeyNeedsACommandOptionOrControlModifier() {
        XCTAssertNil(OverlayHotKey.from(keyCode: UInt16(kVK_ANSI_G), flags: [], characters: "g"))
        XCTAssertNil(OverlayHotKey.from(keyCode: UInt16(kVK_ANSI_G), flags: [.shift], characters: "G"))
        let key = OverlayHotKey.from(keyCode: UInt16(kVK_ANSI_G), flags: [.control, .shift, .option], characters: "g")
        XCTAssertEqual(key?.label, "⌃⌥⇧G")
        XCTAssertEqual(OverlayHotKey.from(keyCode: UInt16(kVK_F5), flags: [.command], characters: nil)?.label, "⌘F5")
    }

    func testMicrophoneOnlyForThePanelSiteOverHTTPS() {
        let grok = SidePanelSite.defaultURL
        XCTAssertEqual(SidePanel.captureDecision(host: "grok.com", protocol: "https", type: .microphone, blocked: false, site: grok), .grant)
        XCTAssertEqual(SidePanel.captureDecision(host: "voice.grok.com", protocol: "https", type: .microphone, blocked: false, site: grok), .grant)
        XCTAssertEqual(SidePanel.captureDecision(host: "grok.com", protocol: "https", type: .camera, blocked: false, site: grok), .deny)
        XCTAssertEqual(SidePanel.captureDecision(host: "grok.com", protocol: "https", type: .microphone, blocked: true, site: grok), .deny)
        XCTAssertEqual(SidePanel.captureDecision(host: "notgrok.com", protocol: "https", type: .microphone, blocked: false, site: grok), .deny)
        XCTAssertEqual(SidePanel.captureDecision(host: "grok.com", protocol: "http", type: .microphone, blocked: false, site: grok), .deny)
        let chatgpt = URL(string: "https://chatgpt.com/")!
        XCTAssertEqual(SidePanel.captureDecision(host: "chatgpt.com", protocol: "https", type: .microphone, blocked: false, site: chatgpt), .grant)
        XCTAssertEqual(SidePanel.captureDecision(host: "grok.com", protocol: "https", type: .microphone, blocked: false, site: chatgpt), .deny)
    }

    func testLocalModelPresets() {
        XCTAssertEqual(LocalModelPreset.allCases.map(\.name), ["Ollama", "LM Studio", "llama.cpp"])
        XCTAssertEqual(LocalModelPreset.ollama.endpoint, BrowserSettings.defaultLocalEndpoint)
        XCTAssertEqual(LocalModelPreset.lmStudio.endpoint, "http://127.0.0.1:1234/v1")
        XCTAssertEqual(LocalModelPreset.llamaCpp.endpoint, "http://127.0.0.1:8080/v1")
        XCTAssertEqual(LocalModelPreset.matching("http://localhost:1234/v1/"), .lmStudio)
        XCTAssertNil(LocalModelPreset.matching("http://127.0.0.1:9999/v1"))
    }

    func testPresetProbeOnlyAsksLoopback() async {
        let remote = await LocalPresetProbe.answers("http://example.com/v1")
        XCTAssertFalse(remote)
    }

    func testColumnWidthPersistsAndIsClamped() {
        let defaults = freshDefaults()
        XCTAssertEqual(SidePanelPrefs(defaults: defaults).columnWidth, SidePanelPrefs.defaultColumnWidth)
        SidePanelPrefs(defaults: defaults).columnWidth = 500
        XCTAssertEqual(SidePanelPrefs(defaults: defaults).columnWidth, 500)
        defaults.set(5000.0, forKey: "grokOverlay.columnWidth")
        XCTAssertEqual(SidePanelPrefs(defaults: defaults).columnWidth, SidePanelPrefs.columnWidths.upperBound)
    }

    func testPageContextText() {
        let context = OverlayPageContext(title: "News", url: URL(string: "https://example.com/a")!, selection: " one\ntwo ")
        XCTAssertEqual(context.linkText, "News\nhttps://example.com/a")
        XCTAssertEqual(context.selectionText, "> one\n> two\n\nFrom News (https://example.com/a)")
        XCTAssertNil(OverlayPageContext(title: "", url: context.url, selection: "  ").selectionText)
    }

    /// The insert script fills a textarea and a rich editor, and says false when there is no box.
    func testInsertScriptFillsMessageBoxes() async throws {
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let window = NSWindow(contentRect: webView.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = webView
        for (html, read) in [
            ("<textarea id=b style='width:300px;height:40px'>hi</textarea>", "document.getElementById('b').value"),
            ("<div id=b contenteditable=true style='width:300px;height:40px'></div>", "document.getElementById('b').innerText"),
        ] {
            try await load(html, in: webView)
            let ok = try await webView.callAsyncJavaScript(SidePanel.insertSource, arguments: ["text": "News\nhttps://e.com"],
                                                           contentWorld: .page)
            XCTAssertEqual(ok as? Bool, true, html)
            let value = try await webView.evaluateJavaScript(read) as? String ?? ""
            XCTAssertTrue(value.contains("News"), value)
            XCTAssertTrue(value.contains("https://e.com"), value)
        }
        try await load("<p>no box</p>", in: webView)
        let none = try await webView.callAsyncJavaScript(SidePanel.insertSource, arguments: ["text": "x"], contentWorld: .page)
        XCTAssertEqual(none as? Bool, false)
    }

    private func load(_ html: String, in webView: WKWebView) async throws {
        webView.loadHTMLString("<html><body>\(html)</body></html>", baseURL: URL(string: "https://grok.com/"))
        for _ in 0..<100 {
            try await Task.sleep(nanoseconds: 50_000_000)
            if !webView.isLoading, (try? await webView.evaluateJavaScript("document.readyState")) as? String == "complete" { return }
        }
    }
}
