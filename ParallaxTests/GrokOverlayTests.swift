import XCTest
import Carbon.HIToolbox
import WebKit
@testable import Parallax

@MainActor
final class GrokOverlayTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "grok.overlay.tests.\(UUID().uuidString)")!
    }

    func testDefaultsAreOptionSpaceAndGrokHome() {
        let prefs = GrokOverlayPrefs(defaults: freshDefaults())
        XCTAssertTrue(prefs.enabled)
        XCTAssertEqual(prefs.hotKey, .standard)
        XCTAssertEqual(prefs.hotKey.label, "⌥Space")
        XCTAssertEqual(prefs.startURL, GrokLink.home)
    }

    func testRemembersOnlyGrokPagesAndPersists() {
        let defaults = freshDefaults()
        let prefs = GrokOverlayPrefs(defaults: defaults)
        let chat = URL(string: "https://grok.com/c/abc123")!
        prefs.remember(chat)
        prefs.remember(URL(string: "https://accounts.x.ai/sign-in")!)
        XCTAssertEqual(prefs.startURL, chat)
        XCTAssertEqual(GrokOverlayPrefs(defaults: defaults).startURL, chat)
    }

    func testSavedBotsPersistAndMatchLoosely() {
        let defaults = freshDefaults()
        let prefs = GrokOverlayPrefs(defaults: defaults)
        let url = URL(string: "https://grok.com/c/abc123")!
        let bot = prefs.save(url: url, title: "Trip planner - Grok")
        XCTAssertEqual(bot?.name, "Trip planner")
        XCTAssertNil(prefs.save(url: URL(string: "https://example.com/")!, title: "Nope"))
        // The same page again does not add a second entry.
        prefs.save(url: URL(string: "https://GROK.com/c/abc123/#top")!, title: "Again")
        XCTAssertEqual(prefs.bots.count, 1)
        XCTAssertEqual(prefs.bot(for: URL(string: "https://grok.com/c/abc123/")!)?.id, bot?.id)

        prefs.rename(bot!, to: "  Planner ")
        let reloaded = GrokOverlayPrefs(defaults: defaults)
        XCTAssertEqual(reloaded.bots.map(\.name), ["Planner"])
        reloaded.remove(reloaded.bots[0])
        XCTAssertTrue(GrokOverlayPrefs(defaults: defaults).bots.isEmpty)
    }

    func testBotNameFallsBackWhenTitleIsJustGrok() {
        XCTAssertEqual(GrokBot.cleanName("Grok", url: URL(string: "https://grok.com/project/xyz")!), "Grok project")
        XCTAssertEqual(GrokBot.cleanName("", url: GrokLink.home), "Grok")
    }

    func testHotKeyNeedsACommandOptionOrControlModifier() {
        XCTAssertNil(OverlayHotKey.from(keyCode: UInt16(kVK_ANSI_G), flags: [], characters: "g"))
        XCTAssertNil(OverlayHotKey.from(keyCode: UInt16(kVK_ANSI_G), flags: [.shift], characters: "G"))
        let key = OverlayHotKey.from(keyCode: UInt16(kVK_ANSI_G), flags: [.control, .shift, .option], characters: "g")
        XCTAssertEqual(key?.label, "⌃⌥⇧G")
        XCTAssertEqual(OverlayHotKey.from(keyCode: UInt16(kVK_F5), flags: [.command], characters: nil)?.label, "⌘F5")
    }

    func testMicrophoneOnlyForGrokOverHTTPS() {
        XCTAssertEqual(GrokOverlay.captureDecision(host: "grok.com", protocol: "https", type: .microphone, blocked: false), .grant)
        XCTAssertEqual(GrokOverlay.captureDecision(host: "voice.grok.com", protocol: "https", type: .microphone, blocked: false), .grant)
        XCTAssertEqual(GrokOverlay.captureDecision(host: "grok.com", protocol: "https", type: .camera, blocked: false), .deny)
        XCTAssertEqual(GrokOverlay.captureDecision(host: "grok.com", protocol: "https", type: .microphone, blocked: true), .deny)
        XCTAssertEqual(GrokOverlay.captureDecision(host: "notgrok.com", protocol: "https", type: .microphone, blocked: false), .deny)
        XCTAssertEqual(GrokOverlay.captureDecision(host: "grok.com", protocol: "http", type: .microphone, blocked: false), .deny)
    }

    func testColumnWidthPersistsAndIsClamped() {
        let defaults = freshDefaults()
        XCTAssertEqual(GrokOverlayPrefs(defaults: defaults).columnWidth, GrokOverlayPrefs.defaultColumnWidth)
        GrokOverlayPrefs(defaults: defaults).columnWidth = 500
        XCTAssertEqual(GrokOverlayPrefs(defaults: defaults).columnWidth, 500)
        defaults.set(5000.0, forKey: "grokOverlay.columnWidth")
        XCTAssertEqual(GrokOverlayPrefs(defaults: defaults).columnWidth, GrokOverlayPrefs.columnWidths.upperBound)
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
            let ok = try await webView.callAsyncJavaScript(GrokOverlay.insertSource, arguments: ["text": "News\nhttps://e.com"],
                                                           contentWorld: .page)
            XCTAssertEqual(ok as? Bool, true, html)
            let value = try await webView.evaluateJavaScript(read) as? String ?? ""
            XCTAssertTrue(value.contains("News"), value)
            XCTAssertTrue(value.contains("https://e.com"), value)
        }
        try await load("<p>no box</p>", in: webView)
        let none = try await webView.callAsyncJavaScript(GrokOverlay.insertSource, arguments: ["text": "x"], contentWorld: .page)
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
