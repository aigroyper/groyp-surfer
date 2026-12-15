import XCTest
import WebKit
@testable import Parallax

/// Adblock Plus and uBlock Origin syntax to WebKit content-blocker rules. The lines are taken
/// from EasyList, EasyPrivacy, uBlock filters and the badware and cookie lists.
final class FilterListConverterTests: XCTestCase {
    private typealias Rule = ContentBlockerRule

    private func convert(_ text: String, level: AdBlockLevel = .standard, cosmetic: Bool = true,
                         include: FilterListConverter.IncludeResolver? = nil) -> (FilterListConverter.Bands, FilterListConverter) {
        var converter = FilterListConverter(options: .init(level: level, cosmetic: cosmetic))
        converter.add(text, listID: "test", url: URL(string: "https://lists.example/filters/main.txt"), include: include)
        let bands = converter.convert()
        return (bands, converter)
    }

    private func blocks(_ line: String, level: AdBlockLevel = .standard) -> [Rule] {
        let (bands, _) = convert(line, level: level)
        return bands.blocks + bands.important
    }

    private func skipReason(_ line: String, level: AdBlockLevel = .standard) -> String? {
        let (bands, converter) = convert(line, level: level)
        XCTAssertEqual(bands.count, 0, "\(line) should be skipped")
        return converter.stats.skipped.keys.first
    }

    private func matches(_ filter: String, _ url: String, caseSensitive: Bool = false) -> Bool {
        let regex = try! NSRegularExpression(pattern: filter, options: caseSensitive ? [] : [.caseInsensitive])
        return regex.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil
    }

    // MARK: Network patterns

    func testHostAnchorAtStandardIsThirdPartyAndCoversFrames() throws {
        let rule = try XCTUnwrap(blocks("||doubleclick.net^").first)
        XCTAssertEqual(rule.urlFilter, #"^[^:]+://+([^:/]+\.)?doubleclick\.net[/:]"#)
        XCTAssertEqual(rule.loadType, "third-party")
        XCTAssertEqual(rule.action, .block)
        XCTAssertTrue(rule.resourceTypes?.contains("document") == true, "ad frames")
        XCTAssertFalse(rule.resourceTypes?.contains("popup") == true, "ABP's default has no pop-ups")
        XCTAssertTrue(matches(rule.urlFilter, "https://securepubads.g.doubleclick.net/tag/js/gpt.js"))
        XCTAssertTrue(matches(rule.urlFilter, "https://doubleclick.net:443/x"))
        XCTAssertFalse(matches(rule.urlFilter, "https://notdoubleclick.net/x"))
        XCTAssertFalse(matches(rule.urlFilter, "https://doubleclick.net.example.com/x"))
        XCTAssertFalse(matches(rule.urlFilter, "https://example.com/?ref=doubleclick.net/"))
    }

    func testAggressiveKeepsFirstPartyBlocking() throws {
        let rule = try XCTUnwrap(blocks("||doubleclick.net^", level: .aggressive).first)
        XCTAssertNil(rule.loadType)
        XCTAssertTrue(rule.resourceTypes?.contains("document") == true, "a bare host also stops the page, as in uBlock")
    }

    func testAggressivePathRuleDoesNotStopThePageYouOpen() {
        let rules = blocks("/adserver/*", level: .aggressive)
        XCTAssertEqual(rules.count, 2)
        XCTAssertEqual(rules[0].urlFilter, "/adserver/")
        XCTAssertNil(rules[0].loadType)
        XCTAssertFalse(rules[0].resourceTypes?.contains("document") == true)
        XCTAssertEqual(rules[1].resourceTypes, ["document"], "third-party frames are still blocked")
        XCTAssertEqual(rules[1].loadType, "third-party")
    }

    func testPlainAndAnchoredPatterns() {
        XCTAssertEqual(blocks("-ad-banner.").first?.urlFilter, #"-ad-banner\."#)
        XCTAssertEqual(blocks("/adserver/*$script").first?.urlFilter, "/adserver/")
        XCTAssertEqual(blocks("/adserver/*$script").first?.resourceTypes, ["script"])
        XCTAssertEqual(blocks("|https://ads.example.com/").first?.urlFilter, #"^https://ads\.example\.com/"#)
        XCTAssertEqual(blocks("&ad_type=$image").first?.urlFilter, "&ad_type=")
        XCTAssertEqual(blocks("*/ads/*.js").first?.urlFilter, #"/ads/.*\.js"#)
        XCTAssertEqual(blocks("||example.com/banner/*/img^").first?.urlFilter.hasPrefix(#"^[^:]+://+([^:/]+\.)?example\.com/banner/.*/img"#), true)
        XCTAssertEqual(blocks("/ad.php?id=(1)").first?.urlFilter, #"/ad\.php\?id=\(1\)"#)
        XCTAssertEqual(blocks(".swf|").first?.urlFilter, #"\.swf$"#)
    }

    func testSeparatorMatchesABPsDefinition() throws {
        let rule = try XCTUnwrap(blocks("^ad_slot^$script").first)
        XCTAssertTrue(matches(rule.urlFilter, "https://x.example/load?ad_slot=1"))
        XCTAssertTrue(matches(rule.urlFilter, "https://x.example/ad_slot/x.js"))
        XCTAssertFalse(matches(rule.urlFilter, "https://x.example/bad_slots/x.js"))
        XCTAssertFalse(matches(rule.urlFilter, "https://x.example/ad_slot_x.js"))
    }

    func testTrailingSeparatorAfterAPathMatchesASeparatorOrTheEnd() {
        let rules = blocks("||example.com/ads.js^")
        XCTAssertEqual(rules.count, 2)
        XCTAssertTrue(rules.contains { matches($0.urlFilter, "https://example.com/ads.js") })
        XCTAssertTrue(rules.contains { matches($0.urlFilter, "https://example.com/ads.js?v=2") })
        XCTAssertFalse(rules.contains { matches($0.urlFilter, "https://example.com/ads.json") })
    }

    func testHostWithWildcard() throws {
        let rule = try XCTUnwrap(blocks("||ad*.example.com^").first)
        XCTAssertTrue(matches(rule.urlFilter, "https://ads1.example.com/x"))
        XCTAssertFalse(matches(rule.urlFilter, "https://cdn.example.org/x"))
    }

    func testRegexRules() {
        XCTAssertEqual(blocks(#"/^https?:\/\/[a-z]{8,15}\.com\/ad/"#).count, 0, "{n} isn't supported")
        XCTAssertEqual(blocks(#"/^https:\/\/[a-z]+\.example\.com\/[0-9a-f]+\.js/$script,3p"#).first?.urlFilter,
                       #"^https:\/\/[a-z]+\.example\.com\/[0-9a-f]+\.js"#)
        XCTAssertEqual(blocks(#"/\.com\/[0-9a-z]+\/[0-9a-z]+\.js$/$script"#).count, 1, "$ at the end is fine")
        XCTAssertEqual(skipReason(#"/\d+\.js/$script"#), "regex WebKit can't run")
        XCTAssertEqual(skipReason(#"/(ads|banners)\.js/"#), "regex WebKit can't run")
        XCTAssertEqual(blocks(#"/^https:\/\/(?:www\.)?example\.com\/ads/"#).count, 1, "a non-capturing group is fine")
        XCTAssertEqual(skipReason(#"/foo(?=bar)/"#), "regex WebKit can't run")
        XCTAssertEqual(skipReason(#"/\bads\b/"#), "regex WebKit can't run")
        XCTAssertEqual(skipReason("/ads\\/é/"), "regex WebKit can't run")
        XCTAssertEqual(skipReason(#"/ads.*?banner/"#), "regex WebKit can't run")
    }

    func testMatchCase() {
        let rule = blocks("/BannerAd/$match-case").first
        XCTAssertEqual(rule?.caseSensitive, true)
        XCTAssertEqual(blocks("/BannerAd/").first?.caseSensitive, false)
    }

    func testHostsFileAndBareHostnames() {
        XCTAssertEqual(blocks("0.0.0.0 ads.example.com").first?.urlFilter, #"^[^:]+://+([^:/]+\.)?ads\.example\.com[/:]"#)
        XCTAssertEqual(blocks("127.0.0.1\ttracker.example.net # comment").first?.urlFilter,
                       #"^[^:]+://+([^:/]+\.)?tracker\.example\.net[/:]"#)
        XCTAssertEqual(blocks("0.0.0.0 0.0.0.0").count, 0)
        XCTAssertEqual(blocks("malware.example.org").first?.urlFilter, #"^[^:]+://+([^:/]+\.)?malware\.example\.org[/:]"#)
        XCTAssertEqual(blocks("-banner-ads.").first?.urlFilter, #"-banner-ads\."#, "not a hostname")
        XCTAssertEqual(blocks("_chartbeat.js").first?.urlFilter, #"_chartbeat\.js"#, "a file name, not a hostname")
        XCTAssertEqual(blocks("adobe_analytics.js").first?.urlFilter, #"adobe_analytics\.js"#)
    }

    // MARK: Options

    func testPartyOptions() {
        XCTAssertEqual(blocks("||ads.example^$third-party").first?.loadType, "third-party")
        XCTAssertEqual(blocks("||ads.example^$3p", level: .aggressive).first?.loadType, "third-party")
        XCTAssertEqual(blocks("||ads.example^$1p", level: .aggressive).first?.loadType, "first-party")
        XCTAssertEqual(blocks("||ads.example^$~third-party", level: .aggressive).first?.loadType, "first-party")
        XCTAssertEqual(blocks("||ads.example^$first-party", level: .aggressive).first?.loadType, "first-party")
        XCTAssertEqual(skipReason("/ads/x.js$1p"), "first-party only (Standard)")
        XCTAssertEqual(skipReason("||example.com/ad/$~third-party"), "first-party only (Standard)")
    }

    func testResourceTypes() {
        XCTAssertEqual(blocks("/ads.$script").first?.resourceTypes, ["script"])
        XCTAssertEqual(blocks("/ads.$image,stylesheet").first?.resourceTypes, ["image", "style-sheet"])
        XCTAssertEqual(blocks("/ads.$css,font").first?.resourceTypes, ["style-sheet", "font"])
        XCTAssertEqual(blocks("/ads.$media").first?.resourceTypes, ["media"])
        XCTAssertEqual(blocks("/ads.$subdocument").first?.resourceTypes, ["document"])
        XCTAssertEqual(blocks("/ads.$frame").first?.resourceTypes, ["document"])
        XCTAssertEqual(blocks("/ads.$xmlhttprequest").first?.resourceTypes, ["raw"])
        XCTAssertEqual(blocks("/ads.$xhr,websocket,other").first?.resourceTypes, ["raw"])
        XCTAssertEqual(blocks("/ads.$ping").first?.resourceTypes, ["ping"])
        XCTAssertEqual(blocks("/ads.$popup").first?.resourceTypes, ["popup"])
        XCTAssertEqual(blocks("/ads.$object,script").first?.resourceTypes, ["script"])
        XCTAssertEqual(skipReason("/ads.$object"), "$object (WebKit has no plug-ins)")
        let notScript = blocks("/ads.$~script").first?.resourceTypes ?? []
        XCTAssertFalse(notScript.contains("script"))
        XCTAssertTrue(notScript.contains("image"))
    }

    func testDocumentRulesStopThePageEvenAtStandard() {
        let rule = blocks("||scam.example^$doc").first
        XCTAssertEqual(rule?.resourceTypes, ["document"])
        XCTAssertNil(rule?.loadType, "a page you open is first-party, so third-party would never match")
        let all = blocks("||malware.example^$all").first
        XCTAssertEqual(all?.resourceTypes?.contains("popup"), true)
        XCTAssertEqual(all?.resourceTypes?.contains("document"), true)
        XCTAssertNil(all?.loadType)
    }

    func testDomainOptions() {
        XCTAssertEqual(blocks("||ads.example^$domain=a.com|b.org").first?.ifDomain, ["*a.com", "*b.org"])
        XCTAssertEqual(blocks("||ads.example^$domain=~a.com").first?.unlessDomain, ["*a.com"])
        XCTAssertEqual(blocks("||ads.example^$from=a.com").first?.ifDomain, ["*a.com"])
        XCTAssertEqual(blocks("*$script,domain=example.com").first?.urlFilter, ".*")
        XCTAssertEqual(blocks("*$script,domain=example.com").first?.ifDomain, ["*example.com"])
        // WebKit can't mix if-domain and unless-domain: keep the sites with no excluded part.
        let split = blocks("||ads.example^$domain=a.com|b.com|~x.a.com").first
        XCTAssertEqual(split?.ifDomain, ["*b.com"])
        XCTAssertNil(split?.unlessDomain)
        XCTAssertEqual(blocks("||ads.example^$domain=a.com|~other.com").first?.ifDomain, ["*a.com"], "an unrelated exclusion changes nothing")
        XCTAssertEqual(skipReason("||ads.example^$domain=a.com|~x.a.com"), "mixed include and exclude domains")
        XCTAssertEqual(skipReason("||ads.example^$domain=google.*"), "$domain WebKit can't match (entity or regex)")
        XCTAssertEqual(skipReason("||ads.example^$domain=~example.*"), "$domain WebKit can't match (entity or regex)")
        XCTAssertEqual(skipReason("*$script"), "pattern matches everything")
    }

    func testUnsupportedOptionsAreSkipped() {
        XCTAssertEqual(skipReason("||googletagmanager.com/gtm.js$script,redirect=googletagmanager_gtm.js"), "$redirect")
        XCTAssertEqual(skipReason("||example.com^$redirect-rule=noopjs"), "$redirect")
        XCTAssertEqual(skipReason("||example.com^$csp=script-src 'self'"), "$csp")
        XCTAssertEqual(skipReason("$removeparam=utm_source"), "$removeparam")
        XCTAssertEqual(skipReason("||example.com/api$xhr,replace=/ads/noads/"), "$replace")
        XCTAssertEqual(skipReason("||example.com^$denyallow=cdn.example.com"), "$denyallow")
        XCTAssertEqual(skipReason("*$script,to=ads.example"), "$to")
        XCTAssertEqual(skipReason("||example.com/out?$urlskip=?url"), "$urlskip or $uritransform")
        XCTAssertEqual(skipReason("||example.com^$header=x-ad:1"), "$header")
        XCTAssertEqual(skipReason("||example.com^$inline-script"), "$csp")
        XCTAssertEqual(skipReason("||example.com^$frobnicate"), "unknown option $frobnicate")
        XCTAssertNotNil(blocks("||ads.example^$script,reason=Scam site").first, "reason is only a label")
        XCTAssertNotNil(blocks("||ads.example^$script,_____").first, "uBlock's no-op option")
    }

    func testNonASCIIPatternIsSkipped() {
        XCTAssertEqual(skipReason("||пример.example^"), "pattern WebKit can't match")
    }

    func testBadFilterCancelsItsTarget() {
        let (bands, converter) = convert("||ads.example^\n||ads.example^$badfilter\n||keep.example^$script\n")
        XCTAssertEqual(bands.blocks.count, 1)
        XCTAssertEqual(bands.blocks.first?.resourceTypes, ["script"])
        XCTAssertEqual(converter.stats.skipped["badfilter"], 2)
    }

    func testImportantBlocksComeAfterExceptions() {
        let (bands, _) = convert("||ads.example^$important\n@@||ads.example^")
        XCTAssertEqual(bands.important.count, 1)
        XCTAssertEqual(bands.exceptions.count, 1)
        let order = bands.ordered.flatMap(\.rules).map(\.action)
        XCTAssertEqual(order, [.ignorePreviousRules, .block])
    }

    // MARK: Exceptions

    func testRequestException() throws {
        let (bands, _) = convert("||example.com/ads/\n@@||example.com/ads/allowed.js$script,domain=example.com")
        let exception = try XCTUnwrap(bands.exceptions.first)
        XCTAssertEqual(exception.action, .ignorePreviousRules)
        XCTAssertEqual(exception.resourceTypes, ["script"])
        XCTAssertEqual(exception.ifDomain, ["*example.com"])
        XCTAssertNil(exception.loadType, "exceptions apply to every load, not only third-party ones")
        let untyped = convert("@@||cdn.example.com/player.js").0.exceptions.first
        XCTAssertNil(untyped?.resourceTypes, "every type, frames included")
    }

    func testDocumentExceptionCoversTheWholeSite() throws {
        let (bands, _) = convert("@@||bank.example^$document\n@@|https://shop.example/checkout$document")
        XCTAssertEqual(bands.documentExceptions.count, 2)
        let site = bands.documentExceptions[0]
        XCTAssertEqual(site.urlFilter, ".*")
        XCTAssertEqual(site.ifDomain, ["*bank.example"])
        XCTAssertNil(site.resourceTypes)
        XCTAssertEqual(bands.documentExceptions[1].ifTopURL, [#"^https://shop\.example/checkout"#])
    }

    func testHidingExceptions() {
        let (bands, _) = convert("@@||news.example^$generichide\n@@||shop.example^$elemhide\n@@||blog.example^$ghide\n@@||x.example^$ehide")
        XCTAssertEqual(bands.generichideExceptions.map(\.ifDomain), [["*news.example"], ["*blog.example"]])
        XCTAssertEqual(bands.elemhideExceptions.map(\.ifDomain), [["*shop.example"], ["*x.example"]])
        XCTAssertEqual(convert("@@||news.example^$generichide", cosmetic: false).0.count, 0)
    }

    // MARK: Cosmetic

    func testGenericAndSiteCosmetics() throws {
        let (bands, converter) = convert("""
        ##.ad-banner
        ###ad_slot
        ##div[id^="div-gpt-ad"]
        example.com,example.org##.sponsored
        ~example.com##.promo-box
        example.com##.sidebar-ad
        """)
        XCTAssertEqual(bands.genericCosmetic.count, 1)
        XCTAssertEqual(bands.genericCosmetic.first?.action, .cssDisplayNone(#".ad-banner, #ad_slot, div[id^="div-gpt-ad"]"#))
        XCTAssertEqual(bands.genericCosmetic.first?.urlFilter, ".*")
        XCTAssertNil(bands.genericCosmetic.first?.ifDomain, "no condition, so WebKit puts it in one shared style sheet")
        XCTAssertEqual(bands.siteCosmetic.count, 3)
        XCTAssertEqual(bands.siteCosmetic[0].ifDomain, ["*example.com", "*example.org"])
        XCTAssertEqual(bands.siteCosmetic[1].unlessDomain, ["*example.com"])
        XCTAssertEqual(bands.siteCosmetic[2].action, .cssDisplayNone(".sidebar-ad"))
        XCTAssertEqual(converter.stats.genericSelectors, 3)
        XCTAssertEqual(converter.stats.siteSelectors, 3)
    }

    func testSelectorsAreGroupedInSmallChunks() {
        let lines = (0..<45).map { "##.ad-\($0)" }.joined(separator: "\n")
        let (bands, _) = convert(lines)
        XCTAssertEqual(bands.genericCosmetic.count, 3)
        let sizes = bands.genericCosmetic.map { rule -> Int in
            if case .cssDisplayNone(let selector) = rule.action { return selector.components(separatedBy: ", ").count }
            return 0
        }
        XCTAssertEqual(sizes, [20, 20, 5])
    }

    func testCosmeticExceptionsDropTheGenericSelector() {
        let (bands, converter) = convert("""
        ##.ad-banner
        ##.keep-me
        example.com#@#.ad-banner
        example.com##.sidebar
        example.com,example.org##.both
        example.com#@#.both
        """)
        XCTAssertEqual(bands.genericCosmetic.first?.action, .cssDisplayNone(".keep-me"))
        XCTAssertEqual(converter.stats.cosmeticExceptions, 2)
        let both = bands.siteCosmetic.first { $0.action == .cssDisplayNone(".both") }
        XCTAssertEqual(both?.ifDomain, ["*example.org"], "the excepted site is taken out")
    }

    func testUnsupportedCosmeticsAreSkipped() {
        XCTAssertEqual(skipReason("example.com##+js(set-constant, adsEnabled, false)"), "scriptlet (##+js)")
        XCTAssertEqual(skipReason("example.com#@#+js(nobab)"), "scriptlet (##+js)")
        XCTAssertEqual(skipReason("example.com##.post:has-text(Sponsored)"), "procedural cosmetic")
        XCTAssertEqual(skipReason("example.com##:xpath(//div[@id=\"ad\"])"), "procedural cosmetic")
        XCTAssertEqual(skipReason("example.com##.ad:upward(2)"), "procedural cosmetic")
        XCTAssertEqual(skipReason("example.com##body:style(overflow: auto !important)"), "procedural cosmetic")
        XCTAssertEqual(skipReason("example.com##.ad:remove()"), "procedural cosmetic")
        XCTAssertEqual(skipReason("example.com##div:matches-css(position: fixed)"), "procedural cosmetic")
        XCTAssertEqual(skipReason("example.com##div:-abp-has(> .ad)"), "procedural cosmetic")
        XCTAssertEqual(skipReason("example.com##^script:has-text(adblock)"), "HTML filter (##^)")
        XCTAssertEqual(skipReason("example.com#?#.ad:-abp-contains(Ad)"), "AdGuard extended cosmetic or HTML filter")
        XCTAssertEqual(skipReason("example.com#$#body { overflow: auto !important; }"), "AdGuard extended cosmetic or HTML filter")
        XCTAssertEqual(skipReason("example.com#%#//scriptlet('abort-on-property-read', 'ads')"), "AdGuard extended cosmetic or HTML filter")
        XCTAssertEqual(skipReason("example.com$$script[tag-content=\"ads\"]"), "AdGuard extended cosmetic or HTML filter")
        XCTAssertEqual(skipReason("google.*##.ad"), "cosmetic domain WebKit can't match")
    }

    func testCosmeticOffDropsHiding() {
        let (bands, _) = convert("##.ad\nexample.com##.promo\n||ads.example^", cosmetic: false)
        XCTAssertEqual(bands.genericCosmetic.count + bands.siteCosmetic.count, 0)
        XCTAssertEqual(bands.blocks.count, 1)
    }

    func testCSSHasIsKept() {
        let (bands, _) = convert("example.com##div.card:has(> a[href*=\"/sponsored/\"])")
        XCTAssertEqual(bands.siteCosmetic.count, 1, "WebKit supports :has()")
    }

    // MARK: Preprocessor

    func testConditionsKeepSafariLines() {
        let (bands, _) = convert("""
        !#if env_chromium
        ||chromium-only.example^
        !#else
        ||not-chromium.example^
        !#endif
        !#if env_safari
        ||safari.example^
        !#endif
        !#if !env_mobile && cap_user_stylesheet
        ||desktop.example^
        !#endif
        !#if cap_html_filtering
        ||html.example^
        !#if env_safari
        ||nested-inside-false.example^
        !#endif
        !#endif
        ! A comment
        [Adblock Plus 2.0]
        # hosts comment
        """)
        let filters = bands.blocks.map(\.urlFilter).joined(separator: " ")
        XCTAssertFalse(filters.contains("chromium-only"))
        XCTAssertTrue(filters.contains("not-chromium"))
        XCTAssertTrue(filters.contains(#"safari\.example"#))
        XCTAssertTrue(filters.contains("desktop"))
        XCTAssertFalse(filters.contains("html"))
        XCTAssertFalse(filters.contains("nested-inside-false"))
        XCTAssertEqual(bands.blocks.count, 3)
    }

    func testIncludesAreFollowedTwoLevelsDeep() {
        var asked: [String] = []
        let files = [
            "https://lists.example/filters/level1.txt": "||level1.example^\n!#include level2.txt",
            "https://lists.example/filters/level2.txt": "||level2.example^\n!#include level3.txt",
            "https://lists.example/filters/level3.txt": "||level3.example^",
        ]
        let (bands, _) = convert("||main.example^\n!#include level1.txt\n!#if env_chromium\n!#include skipped.txt\n!#endif",
                                 include: { path, base in
            guard let url = FilterListStore.includeURL(path, base: base) else { return nil }
            asked.append(url.absoluteString)
            return files[url.absoluteString].map { (url, $0) }
        })
        let filters = bands.blocks.map(\.urlFilter).joined(separator: " ")
        XCTAssertTrue(filters.contains("level1"))
        XCTAssertTrue(filters.contains("level2"))
        XCTAssertFalse(filters.contains("level3"), "two levels, as uBlock Origin")
        XCTAssertFalse(asked.contains { $0.hasSuffix("skipped.txt") })
    }

    func testIncludesStayOnTheListsHost() {
        let base = URL(string: "https://ublockorigin.github.io/uAssets/filters/filters.txt")!
        XCTAssertEqual(FilterListStore.includeURL("filters-2024.txt", base: base)?.absoluteString,
                       "https://ublockorigin.github.io/uAssets/filters/filters-2024.txt")
        XCTAssertNil(FilterListStore.includeURL("https://evil.example/list.txt", base: base))
        XCTAssertNil(FilterListStore.includeURL("http://ublockorigin.github.io/x.txt", base: base))
    }

    // MARK: Lists for WebKit

    func testPartsCarryEveryExceptionAndEndWithTheAllowedSites() throws {
        let text = (0..<30).map { "||ads\($0).example^" }.joined(separator: "\n")
            + "\n##.ad\n@@||ads1.example/ok.js\n@@||site.example^$document\nexample.com##.promo\n@@||news.example^$elemhide"
        let (bands, _) = convert(text)
        let parts = FilterListConverter.parts(bands, siteExceptions: ["www.Allowed.example"], maxRules: 15)
        XCTAssertGreaterThan(parts.count, 2)
        XCTAssertEqual(parts.reduce(0) { $0 + $1.count }, bands.count - bands.exceptionCount + parts.count * (bands.exceptionCount + 1))
        for part in parts {
            XCTAssertLessThanOrEqual(part.count, 15)
            XCTAssertEqual(part.last?.ifTopURL, [WebAdBlock.filter(for: "allowed.example")])
            XCTAssertEqual(part.last?.action, .ignorePreviousRules)
            XCTAssertTrue(part.contains(bands.exceptions[0]))
            XCTAssertTrue(part.contains(bands.documentExceptions[0]))
            XCTAssertTrue(part.contains(bands.elemhideExceptions[0]))
            // Each exception follows every block it overrides.
            if let lastBlock = part.lastIndex(where: { $0.action == .block }), let exception = part.firstIndex(of: bands.exceptions[0]) {
                XCTAssertLessThan(lastBlock, exception)
            }
        }
        let all = parts.flatMap { $0 }.filter { $0.action == .block }
        XCTAssertEqual(Set(all).count, bands.blocks.count, "every block lands in exactly one list")
        XCTAssertEqual(all.count, bands.blocks.count)
    }

    func testOneListWhenItFits() {
        let (bands, _) = convert("||a.example^\n||b.example^")
        let parts = FilterListConverter.parts(bands, siteExceptions: [])
        XCTAssertEqual(parts.count, 1)
        XCTAssertEqual(parts[0].count, 2, "no allowed sites, no last rule")
    }

    func testJSONIsValidAndEscaped() throws {
        let (bands, _) = convert(#"example.com##a[href^="https://ads.example/"]"# + "\n" + #"/ad\.js/$script"#)
        let json = ContentBlockerRule.json(FilterListConverter.parts(bands, siteExceptions: ["a.example"])[0])
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        XCTAssertEqual(decoded.count, 3)
        let action = try XCTUnwrap(decoded[0]["action"] as? [String: Any])
        XCTAssertEqual(action["selector"] as? String, #"a[href^="https://ads.example/"]"#)
        let trigger = try XCTUnwrap(decoded[1]["trigger"] as? [String: Any])
        XCTAssertEqual(trigger["url-filter"] as? String, #"ad\.js"#)
    }

    /// A broad sample of real lines, compiled by WebKit: every rule the converter writes must be
    /// one WebKit accepts, or the whole list fails.
    @MainActor
    func testSampleOfRealLinesCompilesInWebKit() async throws {
        let sample = """
        ||doubleclick.net^
        ||googlesyndication.com^$third-party
        ||google-analytics.com/analytics.js$script
        ||facebook.com/tr/$image
        /adserver/*$script
        -ad-banner.
        &ad_type=$image
        .com/ads/$image,third-party
        |https://ads.example.com/
        ||ads.example.org/banner^$subdocument
        ||example.com/ads.js^
        ||example.com^*/ads/
        ^ad_slot^$script
        .swf|
        /^https:\\/\\/[a-z]+\\.example\\.com\\/[0-9a-f]+\\.js/$script,3p
        /\\.com\\/[0-9a-z]+\\/[0-9a-z]+\\.js$/$script
        /BannerAd/$match-case
        ||cdn.example.net/player/ads/$xhr,domain=video.example|tv.example
        ||track.example^$domain=~shop.example
        ||ads.example^$popup
        ||scam.example^$doc
        ||malware.example^$all
        ||stats.example^$ping,websocket,other,font,media,css
        @@||example.com/ads/allowed.js$script
        @@||bank.example^$document
        @@|https://shop.example/checkout$document
        @@||news.example^$generichide
        @@||shop.example^$elemhide
        ||important.example^$important
        ##.ad-banner
        ###ad_slot
        ##div[id^="div-gpt-ad"]
        ##a[href^="https://www.googleadservices.com/pagead/aclk"]
        example.com,example.org##.sponsored
        ~example.com##.promo-box
        example.com##div.card:has(> a[href*="/sponsored/"])
        example.com#@#.ad-banner
        0.0.0.0 hosts.example.com
        malware.example.org
        """
        let (bands, _) = convert(sample)
        for level in [AdBlockLevel.standard, .aggressive] {
            let (leveled, _) = convert(sample, level: level)
            let json = ContentBlockerRule.json(FilterListConverter.parts(leveled, siteExceptions: ["allowed.example"])[0])
            let error = await Self.compileError(json)
            XCTAssertNil(error, "\(level): \(error ?? "")")
        }
        XCTAssertGreaterThan(bands.count, 30)
    }

    @MainActor
    static func compileError(_ json: String) async -> String? {
        guard let store = WKContentRuleListStore.default() else { return "no store" }
        let id = "parallax.test.filterlists.\(UUID().uuidString)"
        return await withCheckedContinuation { cont in
            store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) { list, error in
                store.removeContentRuleList(forIdentifier: id) { _ in }
                cont.resume(returning: list == nil ? (error.map { String(describing: $0) } ?? "no list") : nil)
            }
        }
    }
}
