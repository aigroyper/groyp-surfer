import XCTest
import WebKit
@testable import Parallax

/// Settings ▸ Advanced security measures.
@MainActor
final class SecurityMeasuresTests: XCTestCase {
    private func makeSettings() -> BrowserSettings {
        BrowserSettings(defaults: UserDefaults(suiteName: "parallax.tests.security.\(UUID().uuidString)")!)
    }

    // MARK: Model and storage

    func testEverySwitchIsOffByDefault() {
        let settings = makeSettings()
        XCTAssertEqual(settings.security, SecurityMeasures())
        XCTAssertEqual(settings.security.enabledCount, 0)
    }

    func testSwitchesPersistPerProfile() {
        let defaults = UserDefaults(suiteName: "parallax.tests.security.persist.\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        settings.security.blockDownloads = true
        settings.security.lockdownMode = true
        let reread = BrowserSettings(defaults: defaults)
        XCTAssertTrue(reread.security.blockDownloads)
        XCTAssertTrue(reread.security.lockdownMode)
        XCTAssertFalse(reread.security.httpsOnly)
        XCTAssertEqual(reread.security.enabledCount, 2)
        XCTAssertTrue(BrowserSettings.profileKeys.contains(BrowserSettings.Keys.security))

        let other = settings.makeEphemeralProfileSettings()
        XCTAssertFalse(other.security.blockDownloads, "another profile keeps its own switches")
    }

    func testDecodingKeepsDefaultsForMissingKeys() throws {
        let data = Data(#"{"blockDownloads":true}"#.utf8)
        let decoded = try JSONDecoder().decode(SecurityMeasures.self, from: data)
        XCTAssertTrue(decoded.blockDownloads)
        XCTAssertFalse(decoded.blockPopups)
        XCTAssertFalse(decoded.lockdownMode)
    }

    func testSettingsPageAddress() {
        XCTAssertEqual(InternalPage(url: URL(string: "parallax://settings/security")!), .settings(.security))
        XCTAssertEqual(InternalPage.settings(.security).url.absoluteString, "parallax://settings/security")
        XCTAssertEqual(SettingsTab.security.title, "Advanced security measures")
        let order = SettingsTab.allCases
        XCTAssertEqual(order.firstIndex(of: .shields), order.firstIndex(of: .privacy).map { $0 + 1 },
                       "Shields sits right after Privacy, as in Chromium")
        XCTAssertEqual(order.firstIndex(of: .security), order.firstIndex(of: .shields).map { $0 + 1 },
                       "then Advanced security measures")
    }

    // MARK: Decisions

    func testDownloadResponsesAreCancelledWhenBlocked() {
        var measures = SecurityMeasures()
        XCTAssertEqual(measures.filter(.download), .download)
        measures.blockDownloads = true
        XCTAssertEqual(measures.filter(.download), .cancel)
        XCTAssertEqual(measures.filter(.allow), .allow)
        // The iframe path (opera.com style) goes through the same filter.
        let frame = TabWebController.responsePolicy(canShowMIMEType: false, isMainFrame: false,
                                                    contentDisposition: nil, frameDownloadsThisPage: 0)
        XCTAssertEqual(measures.filter(frame), .cancel)
    }

    func testPopupsNeedAClickEvenOnAllowedSites() {
        var measures = SecurityMeasures()
        XCTAssertTrue(TabWebController.opensWindowsAutomatically(site: .allow, security: measures))
        XCTAssertFalse(TabWebController.opensWindowsAutomatically(site: .ask, security: measures))
        measures.blockPopups = true
        XCTAssertFalse(TabWebController.opensWindowsAutomatically(site: .allow, security: measures))
    }

    func testHTTPSOnlyRefusesRemoteHTTPButNotLocal() {
        var measures = SecurityMeasures()
        let remote = URL(string: "http://example.com/")!
        XCTAssertFalse(measures.refusesMainFrame(remote))
        measures.httpsOnly = true
        XCTAssertTrue(measures.refusesMainFrame(remote))
        XCTAssertFalse(measures.refusesMainFrame(URL(string: "https://example.com/")!))
        XCTAssertFalse(measures.refusesMainFrame(URL(string: "http://localhost:3000/")!))
        XCTAssertFalse(measures.refusesMainFrame(URL(string: "http://192.168.1.10/")!))
        XCTAssertFalse(measures.refusesMainFrame(URL(string: "http://printer.local/")!))
    }

    func testJavaScriptOffOnlyForRemoteHTTP() {
        var measures = SecurityMeasures()
        XCTAssertTrue(measures.allowsJavaScript(on: URL(string: "http://example.com/")!))
        measures.noJavaScriptOnHTTP = true
        XCTAssertFalse(measures.allowsJavaScript(on: URL(string: "http://example.com/")!))
        XCTAssertTrue(measures.allowsJavaScript(on: URL(string: "https://example.com/")!))
        XCTAssertTrue(measures.allowsJavaScript(on: URL(string: "http://127.0.0.1:8080/")!))
        XCTAssertTrue(measures.allowsJavaScript(on: nil))
    }

    func testPagePreferencesFollowTheSwitches() {
        let page = URL(string: "http://example.com/")!
        let plain = WKWebpagePreferences()
        TabWebController.applySecurity(SecurityMeasures(), to: plain, for: page)
        XCTAssertTrue(plain.allowsContentJavaScript)
        XCTAssertFalse(plain.isLockdownModeEnabled)

        var measures = SecurityMeasures()
        measures.noJavaScriptOnHTTP = true
        measures.lockdownMode = true
        let strict = WKWebpagePreferences()
        TabWebController.applySecurity(measures, to: strict, for: page)
        XCTAssertFalse(strict.allowsContentJavaScript)
        XCTAssertTrue(strict.isLockdownModeEnabled)
    }

    // MARK: Scripts and rules

    func testThirdPartyFrameRulesCompile() async throws {
        let store = try XCTUnwrap(WKContentRuleListStore.default())
        let id = SecurityMeasures.thirdPartyFrameRuleIdentifier
        let list: WKContentRuleList = try await withCheckedThrowingContinuation { cont in
            store.compileContentRuleList(forIdentifier: id,
                                          encodedContentRuleList: SecurityMeasures.thirdPartyFrameRulesJSON) { list, error in
                if let list { cont.resume(returning: list) }
                else { cont.resume(throwing: error ?? URLError(.cannotParseResponse)) }
            }
        }
        XCTAssertEqual(list.identifier, id)
        XCTAssertTrue(SecurityMeasures.thirdPartyFrameRulesJSON.contains("child-frame"))
        XCTAssertTrue(SecurityMeasures.thirdPartyFrameRulesJSON.contains("third-party"))
    }

    func testClipboardScriptInstalledOnlyWhenOn() {
        let settings = makeSettings()
        let host = PageScriptHost(settings: settings)
        let source = SecurityMeasures.clipboardScript.source
        XCTAssertFalse(host.contentController.userScripts.map(\.source).contains(source))
        settings.security.blockClipboardRead = true
        host.applySettings()
        XCTAssertTrue(host.contentController.userScripts.map(\.source).contains(source))
        settings.security.blockClipboardRead = false
        host.applySettings()
        XCTAssertFalse(host.contentController.userScripts.map(\.source).contains(source))
    }

    func testClipboardScriptRefusesReads() async throws {
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(SecurityMeasures.clipboardScript)
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 200, height: 200), configuration: config)
        let loaded = Loaded()
        webView.navigationDelegate = loaded
        webView.loadHTMLString("<p contenteditable>hi</p>", baseURL: URL(string: "https://example.com/"))
        await loaded.wait()
        let read = try await webView.callAsyncJavaScript("""
            try { await navigator.clipboard.readText(); return 'read' } catch (e) { return e.message }
            """, contentWorld: .page) as? String
        XCTAssertEqual(read, "Clipboard reading is turned off")
        let paste = try await webView.callAsyncJavaScript("return document.execCommand('paste')", contentWorld: .page) as? Bool
        XCTAssertEqual(paste, false)
        let copy = try await webView.callAsyncJavaScript("return typeof document.execCommand('selectAll')", contentWorld: .page) as? String
        XCTAssertEqual(copy, "boolean", "other commands still run")
    }

    // MARK: Downloads and messages

    func testBlockedDownloadsAreCountedAndMessagesThrottled() {
        let downloads = DownloadManager()
        var notices: [Notice] = []
        downloads.onNotice = { notices.append($0) }
        let start = Date()
        downloads.noteBlocked(URL(string: "https://example.com/setup.dmg"), now: start)
        downloads.noteBlocked(URL(string: "https://example.com/setup.dmg"), now: start.addingTimeInterval(1))
        XCTAssertEqual(downloads.blockedCount, 2)
        XCTAssertEqual(notices.count, 1, "a second attempt right away doesn't show another message")
        XCTAssertEqual(notices.first?.text, "Download blocked: setup.dmg")
        downloads.noteBlocked(URL(string: "data:text/plain,hi"), now: start.addingTimeInterval(5))
        XCTAssertEqual(notices.count, 2)
        XCTAssertEqual(notices.last?.text, "Download blocked")
    }

    func testStoreKeepsDownloadManagerInStepWithTheSwitch() async {
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false)
        XCTAssertFalse(store.downloads.blocksDownloads)
        store.settings.security.blockDownloads = true
        await settle()
        XCTAssertTrue(store.downloads.blocksDownloads)
        store.settings.security.blockDownloads = false
        await settle()
        XCTAssertFalse(store.downloads.blocksDownloads)
    }

    func testRetryAndResumeDoNothingWhileBlocked() {
        let downloads = DownloadManager()
        downloads.blocksDownloads = true
        let item = DownloadItem(sourceURL: URL(string: "https://example.com/a.zip"), filename: "a.zip")
        item.state = .cancelled
        downloads.retry(item)
        downloads.resume(item)
        XCTAssertEqual(item.state, .cancelled)
        XCTAssertEqual(downloads.blockedCount, 2)
    }

    func testSecurityBlockMessageOpensTheSection() {
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false)
        store.noteSecurityBlock(.externalApp("zoommtg"))
        XCTAssertEqual(store.notice?.text, "Blocked a link to another app (zoommtg:)")
        XCTAssertEqual(store.notice?.actionTitle, "Settings")
        let first = store.notice?.id
        store.noteSecurityBlock(.externalApp("zoommtg"))
        XCTAssertEqual(store.notice?.id, first, "the same block right away isn't shown twice")
        store.notice?.action?()
        XCTAssertEqual(store.settingsTab, .security)
    }

    /// A real page: a `download` link and a hidden iframe serving a file both start nothing.
    func testPageDownloadsAreRefusedWhenBlocked() async throws {
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false)
        store.settings.security.blockDownloads = true
        let tab = try XCTUnwrap(store.selectedTab)
        let loaded = Loaded()
        let previous = tab.webView.navigationDelegate
        // Wait for the page with a plain delegate, then hand control back to the tab.
        tab.webView.navigationDelegate = loaded
        tab.webView.loadHTMLString("""
            <a id="a" download="note.txt" href="data:text/plain,hello">get</a>
            """, baseURL: URL(string: "https://example.com/"))
        await loaded.wait()
        tab.webView.navigationDelegate = previous
        _ = try await tab.webView.callAsyncJavaScript("""
            document.getElementById('a').click();
            const f = document.createElement('iframe');
            f.style.display = 'none';
            f.src = 'data:application/octet-stream;base64,aGVsbG8=';
            document.body.appendChild(f);
            return true
            """, contentWorld: .page)
        for _ in 0..<40 where store.downloads.blockedCount < 2 { await settle(0.05) }
        XCTAssertEqual(store.downloads.blockedCount, 2, "the link and the hidden iframe")
        XCTAssertTrue(store.downloads.items.isEmpty, "nothing reached the download list")
    }

    private func settle(_ seconds: Double = 0.02) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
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
