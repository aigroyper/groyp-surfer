import XCTest
import WebKit
@testable import GroypSurfer

/// The real lists, converted and compiled by WebKit, and the whole path from list files to a
/// page: the store, the rule host, the built-in list handing over, and per-site exceptions.
@MainActor
final class FilterListCompileTests: XCTestCase {
    private var suite = ""
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FilterListCompileTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        if !suite.isEmpty { UserDefaults().removePersistentDomain(forName: suite) }
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    // MARK: Real lists

    /// Downloads the lists (and their includes) the way the app does. Skips when offline.
    private func download(_ ids: [String]) async throws -> [FilterList] {
        let lists = ids.compactMap(FilterListCatalog.list(id:))
        for list in lists {
            let result = await FilterListStore.fetchList(list, into: directory)
            if case .failure(let error) = result {
                throw XCTSkip("Couldn't download \(list.title): \(error)")
            }
        }
        return lists
    }

    private func compile(_ parts: [(json: String, rules: Int)]) async throws -> TimeInterval {
        let store = try XCTUnwrap(WKContentRuleListStore.default())
        let start = Date()
        for (index, part) in parts.enumerated() {
            let id = "groyp.test.real.\(UUID().uuidString)"
            let partStart = Date()
            let error: String? = await withCheckedContinuation { cont in
                store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: part.json) { list, error in
                    cont.resume(returning: list == nil ? (error.map { String(describing: $0) } ?? "no list") : nil)
                }
            }
            print("FILTERLISTS compiled list \(index + 1) of \(parts.count): \(part.rules) rules, \(part.json.utf8.count / 1024) KB JSON, \(String(format: "%.1f", Date().timeIntervalSince(partStart))) s")
            store.removeContentRuleList(forIdentifier: id) { _ in }
            XCTAssertNil(error, "list \(index + 1): \(error ?? "")")
        }
        return Date().timeIntervalSince(start)
    }

    private func convertAndCompile(_ ids: [String], level: AdBlockLevel, name: String) async throws {
        let lists = try await download(ids)
        let config = FilterListRules.Config(lists: lists, options: .init(level: level, cosmetic: true),
                                            exceptions: ["allowed.example"])
        let start = Date()
        let built = try FilterListRules.build(config, directory: directory)
        let convertTime = Date().timeIntervalSince(start)
        let total = built.parts.reduce(0) { $0 + $1.rules }
        print("FILTERLISTS \(name) (\(level.rawValue)): converted in \(String(format: "%.1f", convertTime)) s to \(total) rules in \(built.parts.count) lists")
        print("FILTERLISTS \(name) per list: \(built.rulesPerList.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        print("FILTERLISTS \(name) \(built.stats.summary)")
        XCTAssertGreaterThan(total, 20_000)
        XCTAssertTrue(built.parts.allSatisfy { $0.rules <= FilterListConverter.maxRulesPerList })
        let compileTime = try await compile(built.parts)
        print("FILTERLISTS \(name) (\(level.rawValue)): WebKit compiled \(total) rules in \(String(format: "%.1f", compileTime)) s")
    }

    func testEasyListAndEasyPrivacyCompileInWebKit() async throws {
        try await convertAndCompile(["easylist", "easyprivacy"], level: .standard, name: "EasyList + EasyPrivacy")
    }

    func testEasyListAndEasyPrivacyCompileAtAggressive() async throws {
        try await convertAndCompile(["easylist", "easyprivacy"], level: .aggressive, name: "EasyList + EasyPrivacy")
    }

    func testDefaultListsCompileInWebKit() async throws {
        try await convertAndCompile(FilterListCatalog.defaultIDs, level: .standard, name: "Default lists")
    }

    // MARK: From list files to a page

    private func makeStore(lists: FilterListStore) -> TabStore {
        suite = "FilterListCompileTests.\(UUID().uuidString)"
        let settings = BrowserSettings(defaults: UserDefaults(suiteName: suite)!)
        return TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, settings: settings,
                        pageScripts: PageScriptHost(settings: settings, filterLists: lists))
    }

    private static let page = """
    <html><body>
    <p id="story">Story</p>
    <div class="fl-ad" id="hidden">ad</div>
    <div class="adsbygoogle" id="builtin">built-in selector</div>
    <img src="https://ads.filtertest.example/banner.png">
    <img src="https://cdn.filtertest.example/allowed/ads/banner.png">
    <img src="https://cdn.filtertest.example/ads/x.png">
    <img src="https://securepubads.g.doubleclick.net/pixel.gif">
    <script src="https://connect.facebook.net/en_US/sdk.js"></script>
    <script src="https://accounts.google.com/gsi/client"></script>
    </body></html>
    """

    private func load(_ store: TabStore, as host: String) async throws -> BrowserTab {
        let tab = store.tabs[0]
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            store.pageScripts.whenAdRulesReady { cont.resume() }
        }
        tab.webView.loadHTMLString(Self.page, baseURL: URL(string: "https://\(host)/article"))
        for _ in 0..<60 {
            try await Task.sleep(nanoseconds: 100_000_000)
            if !tab.webView.isLoading { break }
        }
        try await Task.sleep(nanoseconds: 500_000_000)
        return tab
    }

    private func display(_ id: String, in tab: BrowserTab) async throws -> String {
        try await tab.webView.evaluateJavaScript("getComputedStyle(document.getElementById('\(id)')).display") as? String ?? ""
    }

    func testDownloadedListsReplaceTheBuiltInListAndHonorAllowedSites() async throws {
        let lists = FilterListStore(directory: directory)
        let store = makeStore(lists: lists)
        store.settings.enabledFilterLists = ["easylist"]
        store.settings.blockSocialGoogle = true
        store.settings.blockSocialFacebook = true

        // Nothing downloaded: the built-in list is in force.
        var tab = try await load(store, as: "news.example")
        XCTAssertNotNil(tab.blockedHosts["securepubads.g.doubleclick.net"], "built-in list: \(tab.blockedHosts)")
        XCTAssertNil(tab.blockedHosts["ads.filtertest.example"])

        lists.install("""
        ! Title: Test list
        ||ads.filtertest.example^
        /ads/*$image
        @@||cdn.filtertest.example/allowed/
        ##.fl-ad
        """, for: "easylist")
        tab = try await load(store, as: "news.example")
        XCTAssertNotNil(tab.blockedHosts["ads.filtertest.example"], "\(tab.blockedHosts)")
        XCTAssertEqual(tab.blockedHosts["cdn.filtertest.example"], 1, "/ads/ blocked, /allowed/ excepted: \(tab.blockedHosts)")
        XCTAssertNil(tab.blockedHosts["securepubads.g.doubleclick.net"], "the built-in list is replaced: \(tab.blockedHosts)")
        XCTAssertNotNil(tab.blockedHosts["connect.facebook.net"], "social blocking stays on")
        XCTAssertNotNil(tab.blockedHosts["accounts.google.com"])
        let hidden = try await display("hidden", in: tab)
        let story = try await display("story", in: tab)
        XCTAssertEqual(hidden, "none")
        XCTAssertEqual(story, "block")
        if case .ready(let rules, _) = lists.status { XCTAssertEqual(rules, 4) } else { XCTFail("status \(lists.status)") }

        // An allowed site loads everything, from every list.
        store.settings.allowAds(on: "news.example")
        tab = try await load(store, as: "news.example")
        XCTAssertEqual(tab.blockedCount, 0, "\(tab.blockedHosts)")
        let shown = try await display("hidden", in: tab)
        XCTAssertEqual(shown, "block")

        // Cosmetic filtering off keeps network blocking.
        store.settings.blockAds(on: "news.example")
        store.settings.cosmeticFiltering = false
        tab = try await load(store, as: "news.example")
        XCTAssertNotNil(tab.blockedHosts["ads.filtertest.example"])
        let unhidden = try await display("hidden", in: tab)
        XCTAssertEqual(unhidden, "block")

        // All lists off: back to the built-in list.
        store.settings.enabledFilterLists = []
        tab = try await load(store, as: "news.example")
        XCTAssertNotNil(tab.blockedHosts["securepubads.g.doubleclick.net"], "\(tab.blockedHosts)")
        XCTAssertNil(tab.blockedHosts["ads.filtertest.example"])
    }

    /// The band order at work in WebKit: page-wide exceptions, hiding exceptions, and
    /// `$important` blocks that outrank exceptions.
    func testPageExceptionsAndImportantRulesInWebKit() async throws {
        let lists = FilterListStore(directory: directory)
        lists.install("""
        ||ads.filtertest.example^
        ||cdn.filtertest.example^$important
        @@||cdn.filtertest.example^
        ##.fl-ad
        site.example##.adsbygoogle
        @@||trusted.example^$document
        @@||noghide.example^$generichide
        @@||noehide.example^$elemhide
        """, for: "easylist")
        let store = makeStore(lists: lists)
        store.settings.enabledFilterLists = ["easylist"]
        store.settings.blockSocialFacebook = false
        store.settings.blockSocialGoogle = false

        var tab = try await load(store, as: "news.example")
        XCTAssertNotNil(tab.blockedHosts["ads.filtertest.example"], "\(tab.blockedHosts)")
        XCTAssertNotNil(tab.blockedHosts["cdn.filtertest.example"], "$important outranks the exception")

        tab = try await load(store, as: "trusted.example")
        XCTAssertNil(tab.blockedHosts["ads.filtertest.example"], "$document exception: \(tab.blockedHosts)")
        XCTAssertEqual(tab.blockedHosts.keys.sorted(), ["cdn.filtertest.example"], "$important still applies, as in uBlock")
        var hidden = try await display("hidden", in: tab)
        XCTAssertEqual(hidden, "block")

        tab = try await load(store, as: "noghide.example")
        XCTAssertNotNil(tab.blockedHosts["ads.filtertest.example"], "requests are still blocked")
        hidden = try await display("hidden", in: tab)
        XCTAssertEqual(hidden, "block", "generic hiding is off")

        tab = try await load(store, as: "site.example")
        hidden = try await display("hidden", in: tab)
        var builtin = try await display("builtin", in: tab)
        XCTAssertEqual(hidden, "none")
        XCTAssertEqual(builtin, "none", "site-specific hiding")

        tab = try await load(store, as: "noehide.example")
        hidden = try await display("hidden", in: tab)
        builtin = try await display("builtin", in: tab)
        XCTAssertEqual(hidden, "block")
        XCTAssertEqual(builtin, "block")
        XCTAssertNotNil(tab.blockedHosts["ads.filtertest.example"])
    }

    func testCompiledListsAreLookedUpNotCompiledAgain() async throws {
        let lists = FilterListStore(directory: directory)
        lists.install("||lookup.filtertest.example^\n##.fl-ad", for: "easylist")
        let config = FilterListRules.Config(lists: [FilterListCatalog.list(id: "easylist")!], options: .init(), exceptions: [])
        let key = try XCTUnwrap(FilterListRules.key(for: config, directory: directory))
        XCTAssertEqual(key, FilterListRules.key(for: config, directory: directory), "the same input, the same name")
        var other = config
        other.exceptions = ["a.example"]
        XCTAssertNotEqual(key, FilterListRules.key(for: other, directory: directory))
        other = config
        other.options.level = .aggressive
        XCTAssertNotEqual(key, FilterListRules.key(for: other, directory: directory))

        let controller = WKUserContentController()
        final class Count: @unchecked Sendable { var value = 0 }
        let builds = Count()
        let dir = directory!
        let first = AdBlockRules()
        let ready1: Result<Int, Error> = await withCheckedContinuation { cont in
            first.updateGroup("groyp.test.group", key: key, controller: controller, build: {
                builds.value += 1
                return try FilterListRules.build(config, directory: dir).parts
            }, onReady: { cont.resume(returning: $0) })
        }
        XCTAssertEqual(try ready1.get(), 2)
        XCTAssertTrue(first.hasInstalled("groyp.test.group"))
        let identifiers = try XCTUnwrap(first.groupInfo("groyp.test.group")?.identifiers)
        XCTAssertEqual(identifiers, ["groyp.test.group.\(key).1-of-1.2"])

        // Another window: found, not built again.
        let second = AdBlockRules()
        let ready2: Result<Int, Error> = await withCheckedContinuation { cont in
            second.updateGroup("groyp.test.group", key: key, controller: WKUserContentController(), build: {
                builds.value += 1
                return []
            }, onReady: { cont.resume(returning: $0) })
        }
        XCTAssertEqual(try ready2.get(), 2)
        XCTAssertEqual(builds.value, 1)

        let store = try XCTUnwrap(WKContentRuleListStore.default())
        let available: [String] = await withCheckedContinuation { cont in
            store.getAvailableContentRuleListIdentifiers { cont.resume(returning: $0 ?? []) }
        }
        XCTAssertTrue(available.contains(identifiers[0]), "kept in WebKit's store for the next launch")
        for identifier in available where identifier.hasPrefix("groyp.test.group.") {
            store.removeContentRuleList(forIdentifier: identifier) { _ in }
        }
    }

    func testSocialRulesCompileAndSpareTheServicesOwnSites() async throws {
        let json = try XCTUnwrap(SocialBlocking.rulesJSON(SocialBlocking.Service.allCases, exceptions: ["a.example"]))
        let error = await FilterListConverterTests.compileError(json)
        XCTAssertNil(error)
        XCTAssertNil(SocialBlocking.rulesJSON([], exceptions: []))
        XCTAssertNotEqual(SocialBlocking.identifier([.google], exceptions: []), SocialBlocking.identifier([.google, .twitter], exceptions: []))

        // A downloaded list stands in for the built-in one, which blocks facebook.net everywhere.
        let lists = FilterListStore(directory: directory)
        lists.install("||unrelated.filtertest.example^", for: "easylist")
        let store = makeStore(lists: lists)
        store.settings.enabledFilterLists = ["easylist"]
        XCTAssertFalse(store.settings.blockSocialGoogle, "off by default: it breaks Continue with Google")
        XCTAssertFalse(store.settings.blockSocialFacebook, "off by default: it breaks Facebook Login")
        var tab = try await load(store, as: "news.example")
        XCTAssertNil(tab.blockedHosts["connect.facebook.net"], "\(tab.blockedHosts)")
        XCTAssertNil(tab.blockedHosts["accounts.google.com"], "\(tab.blockedHosts)")
        store.settings.blockSocialGoogle = true
        store.settings.blockSocialFacebook = true
        tab = try await load(store, as: "news.example")
        XCTAssertNotNil(tab.blockedHosts["connect.facebook.net"], "\(tab.blockedHosts)")
        XCTAssertNotNil(tab.blockedHosts["accounts.google.com"])
        tab = try await load(store, as: "www.facebook.com")
        XCTAssertNil(tab.blockedHosts["connect.facebook.net"], "Facebook's own site: \(tab.blockedHosts)")
        XCTAssertNotNil(tab.blockedHosts["accounts.google.com"])
        tab = try await load(store, as: "mail.google.co.uk")
        XCTAssertNil(tab.blockedHosts["accounts.google.com"], "any Google domain: \(tab.blockedHosts)")
        store.settings.blockSocialFacebook = false
        tab = try await load(store, as: "news.example")
        XCTAssertNil(tab.blockedHosts["connect.facebook.net"], "\(tab.blockedHosts)")
    }

    func testCatalogMatchesChromiumBuild() {
        XCTAssertEqual(FilterListCatalog.lists.count, 16)
        XCTAssertEqual(FilterListCatalog.defaultIDs, ["easylist", "easyprivacy", "ublock-filters", "ublock-privacy",
                                                      "ublock-badware", "ublock-unbreak", "peter-lowe", "easylist-cookie"])
        XCTAssertEqual(FilterListCatalog.enabled(nil).count, 8)
        XCTAssertEqual(FilterListCatalog.setting(nil, turning: "fanboy-social", on: true).count, 9)
        XCTAssertEqual(FilterListCatalog.setting(nil, turning: "easylist", on: false).first, "easyprivacy")
        XCTAssertEqual(FilterListCatalog.enabled(["phishing", "gone-list"]).map(\.id), ["phishing"])
        XCTAssertTrue(FilterListStore.looksLikeFilterList("[Adblock Plus 2.0]\n! Title: x"))
        XCTAssertFalse(FilterListStore.looksLikeFilterList("<!DOCTYPE html><html>"))
    }
}
