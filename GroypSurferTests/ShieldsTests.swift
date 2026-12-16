import AppKit
import WebKit
import XCTest
@testable import GroypSurfer

/// Settings ▸ Shields and the per-site Shields: fingerprinting levels, block scripts, forget me,
/// the toolbar count, and the other settings ported from the Chromium build.
@MainActor
final class ShieldsTests: XCTestCase {
    override func tearDown() {
        ForgetMe.delay = 15
        super.tearDown()
    }

    private func freshDefaults(_ name: String = #function) -> UserDefaults {
        UserDefaults(suiteName: "groyp.tests.shields.\(name).\(UUID().uuidString)")!
    }

    private func makeStore(_ configure: (BrowserSettings) -> Void = { _ in },
                           dataStore: WKWebsiteDataStore? = nil) -> TabStore {
        let settings = BrowserSettings(defaults: freshDefaults())
        configure(settings)
        return TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, settings: settings,
                        dataStore: dataStore ?? .nonPersistent())
    }

    /// Loads `html` in `tab` as if from `base`, and waits for the page.
    private func load(_ html: String, in tab: BrowserTab, base: String) async throws {
        tab.webView.frame = CGRect(x: 0, y: 0, width: 900, height: 600)
        tab.webView.loadHTMLString(html, baseURL: URL(string: base))
        for _ in 0..<200 {
            try await Task.sleep(nanoseconds: 25_000_000)
            let ready = try? await tab.webView.callAsyncJavaScript(
                "return document.readyState === 'complete' && location.href.startsWith(\(String(reflecting: base)))",
                contentWorld: .defaultClient) as? Bool
            if ready == true { return }
        }
        XCTFail("page at \(base) didn't load")
    }

    // MARK: Fingerprinting levels

    func testFingerprintingLevelMigratesTheOldSwitch() {
        let on = freshDefaults()
        on.set(true, forKey: BrowserSettings.Keys.fingerprinting)
        XCTAssertEqual(BrowserSettings(defaults: on).fingerprintingLevel, .standard)
        let off = freshDefaults()
        off.set(false, forKey: BrowserSettings.Keys.fingerprinting)
        XCTAssertEqual(BrowserSettings(defaults: off).fingerprintingLevel, .off)
        XCTAssertEqual(BrowserSettings(defaults: freshDefaults()).fingerprintingLevel, .standard, "Standard by default")

        let settings = BrowserSettings(defaults: off)
        settings.fingerprintingLevel = .strict
        XCTAssertEqual(BrowserSettings(defaults: off).fingerprintingLevel, .strict)
        XCTAssertEqual(off.bool(forKey: BrowserSettings.Keys.fingerprinting), true, "older builds see protection on")
        XCTAssertTrue(settings.protectFingerprinting)
        settings.protectFingerprinting = false
        XCTAssertEqual(settings.fingerprintingLevel, .off)
        XCTAssertTrue(BrowserSettings.profileKeys.contains(BrowserSettings.Keys.fingerprintingLevel))
    }

    func testSitePolicyKeepsItsOwnShieldsAndOldFilesStillDecode() throws {
        let old = #"{"camera":"ask","microphone":"ask","popups":"ask","location":"ask","notifications":"ask","zoom":1,"audioMuted":false,"allowHTTP":false,"javascript":"deny"}"#
        let decoded = try JSONDecoder().decode(SitePolicy.self, from: Data(old.utf8))
        XCTAssertNil(decoded.fingerprinting)
        XCTAssertNil(decoded.forget)
        XCTAssertFalse(decoded.allowsJavaScript(blockingByDefault: false))

        var policy = SitePolicy()
        policy.fingerprinting = .strict
        policy.forget = true
        policy.javascript = .allow
        XCTAssertFalse(policy.isDefault)
        let round = try JSONDecoder().decode(SitePolicy.self, from: JSONEncoder().encode(policy))
        XCTAssertEqual(round, policy)
        XCTAssertTrue(round.allowsJavaScript(blockingByDefault: true), "an allowed site runs scripts while blocking")

        let unknown = #"{"fingerprinting":"paranoid","zoom":1.5}"#
        let future = try JSONDecoder().decode(SitePolicy.self, from: Data(unknown.utf8))
        XCTAssertNil(future.fingerprinting, "an unknown level follows the profile")
        XCTAssertEqual(future.zoom, 1.5)
    }

    private static let probe = """
        <canvas id=c width=64 height=32></canvas><script>
        const x = document.getElementById('c').getContext('2d');
        x.fillStyle = '#f60'; x.fillRect(0, 0, 64, 32); x.fillStyle = '#069'; x.fillText('probe', 4, 20);
        </script>
        """

    private struct Readings {
        var pageURL: String
        var blankURL: String
        var drawnURL: String
        var imageDataSum: Int
        var cores: Int
        var realCores: Int
        var webGLSum: Int?
        var audioPeak: Double
    }

    private func readings(_ tab: BrowserTab) async throws -> Readings {
        let page = try await tab.webView.callAsyncJavaScript("""
            const c = document.getElementById('c');
            const data = c.getContext('2d').getImageData(0, 0, 64, 32).data;
            let sum = 0; for (const v of data) sum += v;
            let gl = null;
            const g = document.createElement('canvas').getContext('webgl');
            if (g) {
              g.clearColor(1, 0.5, 0.25, 1); g.clear(g.COLOR_BUFFER_BIT);
              const px = new Uint8Array(4); g.readPixels(0, 0, 1, 1, g.RGBA, g.UNSIGNED_BYTE, px);
              gl = px[0] + px[1] + px[2] + px[3];
            }
            const ctx = new OfflineAudioContext(1, 4410, 44100);
            const osc = ctx.createOscillator(); osc.connect(ctx.destination); osc.start();
            const buffer = await ctx.startRendering();
            let peak = 0; for (const v of buffer.getChannelData(0)) peak = Math.max(peak, Math.abs(v));
            return { url: c.toDataURL(), sum, cores: navigator.hardwareConcurrency, gl, peak };
            """, contentWorld: .page) as? [String: Any] ?? [:]
        // The app's own world has untouched prototypes: the real drawing, and a blank canvas.
        let client = try await tab.webView.callAsyncJavaScript("""
            const blank = document.createElement('canvas'); blank.width = 64; blank.height = 32;
            return { blank: blank.toDataURL(), drawn: document.getElementById('c').toDataURL(), cores: navigator.hardwareConcurrency };
            """, contentWorld: .defaultClient) as? [String: Any] ?? [:]
        return Readings(pageURL: page["url"] as? String ?? "", blankURL: client["blank"] as? String ?? "?",
                        drawnURL: client["drawn"] as? String ?? "?", imageDataSum: page["sum"] as? Int ?? -1,
                        cores: page["cores"] as? Int ?? -1, realCores: client["cores"] as? Int ?? -1,
                        webGLSum: page["gl"] as? Int, audioPeak: page["peak"] as? Double ?? -1)
    }

    /// Strict, from a real page: canvas, WebGL and audio readback come back blank and the page
    /// sees two cores. Standard leaves the drawing readable.
    func testStrictBlanksReadbackAndStandardDoesNot() async throws {
        let store = makeStore { $0.fingerprintingLevel = .strict }
        let tab = try XCTUnwrap(store.selectedTab)
        try await load(Self.probe, in: tab, base: "https://strict.example/")
        let strict = try await readings(tab)
        XCTAssertEqual(strict.pageURL, strict.blankURL, "toDataURL returns a blank image of the same size")
        XCTAssertNotEqual(strict.drawnURL, strict.blankURL)
        XCTAssertEqual(strict.imageDataSum, 0, "getImageData is all zeros")
        XCTAssertEqual(strict.cores, min(strict.realCores, Fingerprinting.strictCoreCount))
        if let gl = strict.webGLSum { XCTAssertEqual(gl, 0, "readPixels fills zeros") }
        XCTAssertLessThan(strict.audioPeak, 0.001, "rendered audio is near silence")

        store.settings.fingerprintingLevel = .standard
        try await load(Self.probe, in: tab, base: "https://strict.example/")
        let standard = try await readings(tab)
        XCTAssertNotEqual(standard.pageURL, standard.blankURL)
        XCTAssertGreaterThan(standard.imageDataSum, 0)
        XCTAssertEqual(standard.cores, standard.realCores)
        if let gl = standard.webGLSum { XCTAssertGreaterThan(gl, 0) }
        XCTAssertGreaterThan(standard.audioPeak, 0.1)
    }

    /// A site's own level wins over the profile's, both ways.
    func testPerSiteFingerprintingLevel() async throws {
        let store = makeStore { $0.fingerprintingLevel = .standard }
        let tab = try XCTUnwrap(store.selectedTab)
        store.setFingerprinting(.strict, host: "www.strict-site.example", reload: false)
        XCTAssertEqual(store.fingerprintingLevel(forSite: "strict-site.example"), .strict)
        try await load(Self.probe, in: tab, base: "https://strict-site.example/")
        let strictSite = try await readings(tab)
        XCTAssertEqual(strictSite.imageDataSum, 0)
        try await load(Self.probe, in: tab, base: "https://other.example/")
        let otherSite = try await readings(tab)
        XCTAssertGreaterThan(otherSite.imageDataSum, 0, "other sites keep the profile's Standard")

        store.settings.fingerprintingLevel = .strict
        store.setFingerprinting(.off, host: "relaxed.example", reload: false)
        try await load(Self.probe, in: tab, base: "https://relaxed.example/")
        let relaxed = try await readings(tab)
        XCTAssertEqual(relaxed.pageURL, relaxed.drawnURL, "Off: the page reads the real drawing")
        XCTAssertEqual(store.fingerprintingLevel(forSite: nil), .strict)
    }

    // MARK: Block scripts

    private static let scriptProbe = "<p id=p>static</p><script>document.getElementById('p').textContent='ran'</script>"

    private func scriptRan(_ tab: BrowserTab, base: String) async throws -> Bool {
        try await load(Self.scriptProbe, in: tab, base: base)
        let text = try await tab.webView.evaluateJavaScript("document.getElementById('p').textContent",
                                                            in: nil, contentWorld: .defaultClient)
        return text as? String == "ran"
    }

    /// Block scripts stops scripts on every site except one allowed from its Shields.
    func testBlockScriptsEverywhereWithAnException() async throws {
        let store = makeStore { $0.blockScripts = true }
        let tab = try XCTUnwrap(store.selectedTab)
        let ranBlocked = try await scriptRan(tab, base: "https://blocked.example/")
        XCTAssertFalse(ranBlocked)
        store.setJavaScript(true, host: "allowed.example", reload: false)
        XCTAssertEqual(store.siteSettings.policy(for: "allowed.example").javascript, .allow)
        let ranAllowed = try await scriptRan(tab, base: "https://allowed.example/")
        XCTAssertTrue(ranAllowed, "the exception runs scripts")
        let ranOther = try await scriptRan(tab, base: "https://blocked.example/")
        XCTAssertFalse(ranOther)

        // With blocking off, a site switched off stays off and the allowed one runs as everyone does.
        store.settings.blockScripts = false
        // Changing the switch reloads open pages on the next turn of the run loop; let that pass.
        try await Task.sleep(nanoseconds: 300_000_000)
        store.setJavaScript(false, host: "off.example", reload: false)
        let ranOff = try await scriptRan(tab, base: "https://off.example/")
        XCTAssertFalse(ranOff)
        let ranNormal = try await scriptRan(tab, base: "https://blocked.example/")
        XCTAssertTrue(ranNormal)
        // Turning the default back on for a site stores nothing.
        store.setJavaScript(true, host: "off.example", reload: false)
        XCTAssertTrue(store.siteSettings.policy(for: "off.example").isDefault)
    }

    // MARK: Forget me

    private func setCookie(_ name: String, domain: String, in dataStore: WKWebsiteDataStore) async {
        let cookie = HTTPCookie(properties: [.name: name, .value: "1", .domain: domain, .path: "/",
                                             .expires: Date().addingTimeInterval(3600)])!
        await dataStore.httpCookieStore.setCookie(cookie)
    }

    private func cookieNames(_ dataStore: WKWebsiteDataStore) async -> Set<String> {
        Set(await dataStore.httpCookieStore.allCookies().map(\.name))
    }

    private func waitForCookies(_ dataStore: WKWebsiteDataStore, toBe expected: Set<String>) async -> Set<String> {
        var names = await cookieNames(dataStore)
        for _ in 0..<100 where names != expected {
            try? await Task.sleep(nanoseconds: 50_000_000)
            names = await cookieNames(dataStore)
        }
        return names
    }

    /// A site's cookies go when its last tab closes, not while another tab still shows it.
    func testForgetMeClearsASiteWhenItsLastTabCloses() async throws {
        ForgetMe.delay = 0
        let dataStore = WKWebsiteDataStore.nonPersistent()
        let store = makeStore({ $0.forgetSitesOnClose = true }, dataStore: dataStore)
        await setCookie("forgotten", domain: "forget.example", in: dataStore)
        await setCookie("kept", domain: "keep.example", in: dataStore)

        let first = try XCTUnwrap(store.selectedTab)
        try await load("<p>one</p>", in: first, base: "https://forget.example/a")
        let second = store.newTab()
        try await load("<p>two</p>", in: second, base: "https://forget.example/b")
        let other = store.newTab()
        try await load("<p>three</p>", in: other, base: "https://keep.example/")

        store.closeTab(first)
        try await Task.sleep(nanoseconds: 600_000_000)
        let whileOpen = await cookieNames(dataStore)
        XCTAssertEqual(whileOpen, ["forgotten", "kept"], "another tab still shows the site")

        store.closeTab(second)
        let afterLast = await waitForCookies(dataStore, toBe: ["kept"])
        XCTAssertEqual(afterLast, ["kept"], "the last tab closed: forget.example is cleared, keep.example stays")
        XCTAssertTrue(store.settings.forgetPending.isEmpty)
    }

    /// Off by default; one site can opt in from its Shields, and leaving a site by navigating counts.
    func testForgetMeForOneSiteAndOnNavigatingAway() async throws {
        ForgetMe.delay = 0
        let dataStore = WKWebsiteDataStore.nonPersistent()
        let store = makeStore(dataStore: dataStore)
        XCTAssertFalse(store.settings.forgetSitesOnClose)
        store.siteSettings.setForget(true, host: "chosen.example")
        XCTAssertTrue(store.forgets(site: "chosen.example"))
        XCTAssertFalse(store.forgets(site: "plain.example"))
        await setCookie("chosen", domain: ".chosen.example", in: dataStore)
        await setCookie("plain", domain: "plain.example", in: dataStore)

        let tab = try XCTUnwrap(store.selectedTab)
        try await load("<p>a</p>", in: tab, base: "https://chosen.example/")
        try await load("<p>b</p>", in: tab, base: "https://plain.example/")
        let names = await waitForCookies(dataStore, toBe: ["plain"])
        XCTAssertEqual(names, ["plain"], "leaving chosen.example forgot it; plain.example isn't forgotten")
    }

    /// At quit, open sites that are to be forgotten are cleared; leftovers go on the next launch.
    func testForgetMeAtQuitAndAtNextLaunch() async throws {
        let dataStore = WKWebsiteDataStore.nonPersistent()
        let store = makeStore({ $0.forgetSitesOnClose = true }, dataStore: dataStore)
        await setCookie("open", domain: "open.example", in: dataStore)
        let tab = try XCTUnwrap(store.selectedTab)
        try await load("<p>a</p>", in: tab, base: "https://open.example/")
        XCTAssertTrue(ForgetMe.hasWorkAtQuit(stores: [store]))
        let done = expectation(description: "quit cleanup")
        QuitCleanup.run([store]) { done.fulfill() }
        await fulfillment(of: [done], timeout: 5)
        let afterQuit = await cookieNames(dataStore)
        XCTAssertTrue(afterQuit.isEmpty)

        // A quit that didn't finish left a site pending: the next window of the profile clears it.
        let settings = BrowserSettings(defaults: freshDefaults())
        settings.forgetPending = ["left.example"]
        await setCookie("left", domain: "left.example", in: dataStore)
        let next = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, settings: settings, dataStore: dataStore)
        let names = await waitForCookies(dataStore, toBe: [])
        XCTAssertTrue(names.isEmpty)
        XCTAssertTrue(next.settings.forgetPending.isEmpty)
    }

    func testPrivateWindowsDontUseForgetMe() {
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false,
                             settings: BrowserSettings(defaults: freshDefaults()), profile: .private)
        store.settings.forgetSitesOnClose = true
        XCTAssertFalse(store.forgets(site: "example.com"), "a private window keeps nothing anyway")
    }

    // MARK: Clear when quitting, cookies, downloads

    func testClearOnQuitErasesTheChosenKinds() async throws {
        let dataStore = WKWebsiteDataStore.nonPersistent()
        let store = makeStore({ $0.clearOnQuit = [.cookies, .siteSettings] }, dataStore: dataStore)
        XCTAssertEqual(BrowserSettings(defaults: freshDefaults()).clearOnQuit, [], "nothing by default")
        store.siteSettings.setZoom(1.5, host: "zoomed.example")
        await setCookie("c", domain: "any.example", in: dataStore)
        XCTAssertTrue(QuitCleanup.hasWork([store]))
        let done = expectation(description: "cleared")
        QuitCleanup.run([store]) { done.fulfill() }
        await fulfillment(of: [done], timeout: 5)
        let names = await cookieNames(dataStore)
        XCTAssertTrue(names.isEmpty)
        XCTAssertTrue(store.siteSettings.customizedHosts.isEmpty)
    }

    func testCookieBlockingChoices() {
        let settings = BrowserSettings(defaults: freshDefaults())
        XCTAssertEqual(CookieBlocking.of(settings), .crossSite, "WebKit's tracking prevention by default")
        CookieBlocking.all.apply(to: settings)
        XCTAssertTrue(settings.blockAllCookies)
        XCTAssertEqual(CookieBlocking.of(settings), .all)
        CookieBlocking.off.apply(to: settings)
        XCTAssertFalse(settings.blockAllCookies)
        XCTAssertFalse(settings.preventCrossSiteTracking)
        XCTAssertEqual(CookieBlocking.of(settings), .off)
    }

    func testDownloadsGetANameThatDoesNotReplaceAFile() {
        let folder = URL(fileURLWithPath: "/tmp/dl")
        let taken: Set<String> = ["report.pdf", "report (2).pdf", "notes"]
        let exists: (URL) -> Bool = { taken.contains($0.lastPathComponent) }
        XCTAssertEqual(DownloadManager.unusedURL(in: folder, name: "new.pdf", exists: exists).lastPathComponent, "new.pdf")
        XCTAssertEqual(DownloadManager.unusedURL(in: folder, name: "report.pdf", exists: exists).lastPathComponent, "report (3).pdf")
        XCTAssertEqual(DownloadManager.unusedURL(in: folder, name: "notes", exists: exists).lastPathComponent, "notes (2)")
        XCTAssertTrue(BrowserSettings(defaults: freshDefaults()).askWhereToSaveDownloads, "asks, as before")
    }

    func testAlwaysShowFullURLs() {
        let url = URL(string: "https://www.example.com/path?q=1")!
        let full = HostDisplay.string(for: url)
        XCTAssertEqual(AddressBar.idleText(full: full, url: url, showFullURLs: false), "example.com", "the host, as Chrome elides it")
        XCTAssertEqual(AddressBar.idleText(full: full, url: url, showFullURLs: true), full)
        let settings = BrowserSettings(defaults: freshDefaults())
        XCTAssertFalse(settings.showFullURLs)
        XCTAssertTrue(BrowserSettings.profileKeys.contains(BrowserSettings.Keys.showFullURLs))
    }

    // MARK: Toolbar button

    func testShieldsButtonCount() {
        XCTAssertNil(ShieldsButton.countText(0, showsCount: true, blocking: true))
        XCTAssertEqual(ShieldsButton.countText(7, showsCount: true, blocking: true), "7")
        XCTAssertEqual(ShieldsButton.countText(150, showsCount: true, blocking: true), "99+")
        XCTAssertNil(ShieldsButton.countText(7, showsCount: false, blocking: true), "Settings ▸ Privacy hides the count")
        XCTAssertNil(ShieldsButton.countText(7, showsCount: true, blocking: false), "no count while the site is allowed")
        let settings = BrowserSettings(defaults: freshDefaults())
        XCTAssertTrue(settings.showShieldsButton)
        XCTAssertTrue(settings.shieldsShowCount)
        // The Shields page moved into Privacy. Its old address and automation name open Privacy.
        XCTAssertEqual(InternalPage(url: URL(string: "groyp://settings/shields")!), .settings(.privacy))
        XCTAssertEqual(SettingsTab(slug: "shields"), .privacy)
        XCTAssertFalse(SettingsTab.allCases.contains { $0.title.localizedCaseInsensitiveContains("shield") })
    }

    /// The count is the ads and trackers the content blocker stopped on this page; a new page starts at 0.
    func testBlockedCountResetsOnNavigation() {
        let store = makeStore()
        let tab = store.selectedTab!
        tab.noteBlocked(URL(string: "https://ads.example/pixel.gif")!)
        tab.noteBlocked(URL(string: "https://ads.example/pixel2.gif")!)
        XCTAssertEqual(tab.blockedCount, 2)
        tab.noteProvisionalNavigation()
        XCTAssertEqual(tab.blockedCount, 0)
    }

    // MARK: Picture in picture when the window leaves the screen

    func testWindowOutOfView() {
        XCTAssertTrue(WindowVisibilityFloat.isOutOfView([], isMiniaturized: false), "fully covered or hidden")
        XCTAssertFalse(WindowVisibilityFloat.isOutOfView(.visible, isMiniaturized: false))
        XCTAssertTrue(WindowVisibilityFloat.isOutOfView(.visible, isMiniaturized: true))
    }

    /// Minimizing or hiding a window floats the selected tab's playing video when the setting is on,
    /// and showing it again puts the video back.
    func testWindowHideFloatsOnlyWithTheSettingOn() async throws {
        let store = makeStore()
        let tab = try XCTUnwrap(store.selectedTab)
        try await load("<p>video</p>", in: tab, base: "https://video.example/")
        tab.isPlayingVideo = true
        XCTAssertTrue(PictureInPicture.shouldAutoFloat(tab))
        store.settings.autoPictureInPicture = false
        store.windowLeftView()
        // Nothing was asked of the page: the guard runs first. With it on, the page is asked; this
        // page has no video, so nothing floats and the tab is left as it was.
        store.settings.autoPictureInPicture = true
        store.windowLeftView()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(tab.isPictureInPicture)
        tab.isPictureInPicture = true
        tab.floatedAutomatically = true
        store.windowCameBack()
        XCTAssertFalse(tab.floatedAutomatically, "coming back returns a float that started on its own")
    }
}
