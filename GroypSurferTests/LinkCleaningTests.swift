import XCTest
@testable import GroypSurfer

/// Link cleaning (Core/LinkCleaning.swift): tracking parameters, redirectors and AMP, ported from
/// the Chromium build's navigation privacy throttle.
final class LinkCleaningTests: XCTestCase {
    private func u(_ s: String) -> URL { URL(string: s)! }

    private func clean(_ s: String, from source: String?, _ options: LinkCleaning.Options = .all) -> String? {
        LinkCleaning.clean(u(s), from: source, options: options)?.absoluteString
    }

    // MARK: Sites

    func testRegistrableDomain() {
        XCTAssertEqual(RegistrableDomain.site(of: "www.example.com"), "example.com")
        XCTAssertEqual(RegistrableDomain.site(of: "a.b.example.com"), "example.com")
        XCTAssertEqual(RegistrableDomain.site(of: "example.com"), "example.com")
        XCTAssertEqual(RegistrableDomain.site(of: "news.bbc.co.uk"), "bbc.co.uk")
        XCTAssertEqual(RegistrableDomain.site(of: "bbc.co.uk"), "bbc.co.uk")
        XCTAssertEqual(RegistrableDomain.site(of: "www.google.com.au"), "google.com.au")
        XCTAssertEqual(RegistrableDomain.site(of: "alice.github.io"), "alice.github.io")
        XCTAssertEqual(RegistrableDomain.site(of: "docs.alice.github.io"), "alice.github.io")
        XCTAssertEqual(RegistrableDomain.site(of: "WWW.Example.COM."), "example.com")
        XCTAssertEqual(RegistrableDomain.site(of: "192.168.1.20"), "192.168.1.20")
        XCTAssertEqual(RegistrableDomain.site(of: "[::1]"), "::1")
        XCTAssertEqual(RegistrableDomain.site(of: "localhost"), "localhost")
    }

    // MARK: Tracking parameters

    func testStripsListedParametersAndKeepsTheRest() {
        let messy = u("https://shop.example/item?id=7&fbclid=abc&gclid=x&utm_source=news&color=red&_hsenc=q&mc_eid=1")
        XCTAssertEqual(LinkCleaning.strippingTrackingParameters(from: messy)?.absoluteString,
                       "https://shop.example/item?id=7&color=red")
        XCTAssertNil(LinkCleaning.strippingTrackingParameters(from: u("https://shop.example/item?id=7")))
        XCTAssertEqual(LinkCleaning.strippingTrackingParameters(from: u("https://ex.com/a?fbclid=1#top"))?.absoluteString,
                       "https://ex.com/a#top")
        // Names are compared without regard to case; the rest of the query keeps its encoding.
        XCTAssertEqual(LinkCleaning.strippingTrackingParameters(from: u("https://ex.com/?q=a%20b+c&FBCLID=1&x=%2F"))?.absoluteString,
                       "https://ex.com/?q=a%20b+c&x=%2F")
        XCTAssertNil(LinkCleaning.strippingTrackingParameters(from: u("ftp://ex.com/?fbclid=1")))
    }

    func testSiteSpecificParameters() {
        XCTAssertEqual(LinkCleaning.strippingTrackingParameters(from: u("https://www.instagram.com/p/abc/?igshid=xyz"))?.absoluteString,
                       "https://www.instagram.com/p/abc/")
        XCTAssertNil(LinkCleaning.strippingTrackingParameters(from: u("https://example.com/?igshid=xyz")))
        XCTAssertEqual(LinkCleaning.strippingTrackingParameters(from: u("https://x.com/user/status/1?ref_src=twsrc"))?.absoluteString,
                       "https://x.com/user/status/1")
        XCTAssertNil(LinkCleaning.strippingTrackingParameters(from: u("https://example.com/?ref_src=a")))
        XCTAssertEqual(LinkCleaning.strippingTrackingParameters(from: u("https://ex.com/offer?mkt_tok=abc"))?.absoluteString,
                       "https://ex.com/offer")
        // Marketo's token is needed on unsubscribe links.
        XCTAssertNil(LinkCleaning.strippingTrackingParameters(from: u("https://ex.com/unsubscribe?mkt_tok=abc")))
    }

    func testParametersAreStrippedOnlyComingFromAnotherSite() {
        let link = "https://news.example.com/story?id=1&fbclid=abc"
        // From another site, or the address bar: stripped.
        XCTAssertEqual(clean(link, from: "facebook.com"), "https://news.example.com/story?id=1")
        XCTAssertEqual(clean(link, from: nil), "https://news.example.com/story?id=1")
        XCTAssertEqual(clean(link, from: ""), "https://news.example.com/story?id=1")
        // A site's own links (subdomains included) keep their parameters.
        XCTAssertNil(clean(link, from: "news.example.com"))
        XCTAssertNil(clean(link, from: "www.example.com"))
        // Setting off: nothing happens.
        XCTAssertNil(clean(link, from: nil, .none))
        XCTAssertNil(clean(link, from: nil, LinkCleaning.Options(stripParameters: false, debounce: true, deAmp: true)))
    }

    func testSameSiteRedirectorHopStillStripsAfterDebounce() {
        // The redirector was skipped, so the destination is cleaned even though the link was same-site.
        let wrapped = "https://www.google.com/url?q=https%3A%2F%2Fexample.org%2Fa%3Fgclid%3D1%26k%3D2"
        XCTAssertEqual(clean(wrapped, from: "www.google.com"), "https://example.org/a?k=2")
        // Without stripping, only the hop is skipped.
        XCTAssertEqual(clean(wrapped, from: "www.google.com", LinkCleaning.Options(stripParameters: false, debounce: true, deAmp: false)),
                       "https://example.org/a?gclid=1&k=2")
    }

    func testNavigationPolicyStillDropsTrackers() {
        let messy = u("https://ex.com/a?utm_source=x&ok=1&fbclid=z&gclid=q")
        XCTAssertEqual(NavigationPolicy.droppingTrackers(from: messy)?.absoluteString, "https://ex.com/a?ok=1")
    }

    // MARK: Redirectors

    func testEachRedirector() {
        let dest = "https://example.org/page"
        let enc = "https%3A%2F%2Fexample.org%2Fpage"
        let cases: [(String, String)] = [
            ("https://www.google.com/url?sa=t&q=\(enc)", dest),
            ("https://www.google.com/url?url=\(enc)&sa=t", dest),
            ("https://www.google.co.uk/url?q=\(enc)", dest),
            ("https://www.google.com/imgres?imgurl=https%3A%2F%2Fimg.example%2Fa.jpg&imgrefurl=\(enc)", dest),
            ("https://www.googleadservices.com/pagead/aclk?adurl=\(enc)", ""),  // not google.<tld>
            ("https://www.google.com/aclk?sa=l&adurl=\(enc)", dest),
            ("https://l.facebook.com/l.php?u=\(enc)&h=AT0", dest),
            ("https://lm.facebook.com/l.php?u=\(enc)", dest),
            ("https://l.messenger.com/l.php?u=\(enc)", dest),
            ("https://l.instagram.com/?u=\(enc)&e=AT", dest),
            ("https://l.threads.net/?u=\(enc)", dest),
            ("https://l.threads.com/?u=\(enc)", dest),
            ("https://out.reddit.com/t3_abc?url=\(enc)&token=x", dest),
            ("https://www.youtube.com/redirect?event=video_description&q=\(enc)", dest),
            ("https://steamcommunity.com/linkfilter/?url=\(enc)", dest),
            ("https://steamcommunity.com/linkfilter/?u=\(enc)", dest),
            ("https://slack-redir.net/link?url=\(enc)", dest),
            ("https://t.umblr.com/redirect?z=\(enc)&t=x", dest),
            ("https://away.vk.com/away.php?to=\(enc)", dest),
            ("https://vk.com/away.php?to=\(enc)", dest),
            ("https://www.linkedin.com/redir/redirect?url=\(enc)", dest),
            ("https://nam02.safelinks.protection.outlook.com/?url=\(enc)&data=x", dest),
            ("https://duckduckgo.com/l/?uddg=\(enc)&rut=x", dest),
            ("https://go.redirectingat.com/?id=1&url=\(enc)", dest),
            ("https://go.skimresources.com/?id=1&url=\(enc)", dest),
            ("https://click.linksynergy.com/deeplink?id=x&murl=\(enc)", dest),
            ("https://click.linksynergy.com/link?id=x&RD_PARM1=\(enc)", dest),
            ("https://www.awin1.com/cread.php?awinmid=1&ued=\(enc)", dest),
            ("https://www.awin1.com/cread.php?awinmid=1&p=\(enc)", dest),
            ("https://www.shareasale.com/r.cfm?b=1&urllink=example.org%2Fpage", dest),
            ("https://exit.sc/?url=\(enc)", dest),
            ("https://href.li/?https://example.org/page", dest),
            ("https://www.deviantart.com/users/outgoing?https://example.org/page", dest),
            ("https://r.search.yahoo.com/_ylt=Aw/RV=2/RE=1/RO=10/RU=\(enc)/RK=2/RS=x", dest),
        ]
        for (link, expected) in cases {
            XCTAssertEqual(LinkCleaning.debounced(u(link))?.absoluteString ?? "", expected, link)
        }
    }

    func testRedirectorRules() {
        // A target on the redirector's own site isn't skipped.
        XCTAssertNil(LinkCleaning.debounced(u("https://www.google.com/url?q=https%3A%2F%2Fmaps.google.com%2F")))
        // A value that isn't a web address isn't followed.
        XCTAssertNil(LinkCleaning.debounced(u("https://www.google.com/url?q=hello+world")))
        XCTAssertNil(LinkCleaning.debounced(u("https://www.google.com/url?q=javascript%3Aalert(1)")))
        // Other paths on a redirector host are ordinary pages.
        XCTAssertNil(LinkCleaning.debounced(u("https://www.google.com/search?q=https%3A%2F%2Fexample.org%2F")))
        XCTAssertNil(LinkCleaning.debounced(u("https://www.facebook.com/l.php?u=https%3A%2F%2Fexample.org%2F")))
        XCTAssertNil(LinkCleaning.debounced(u("https://www.youtube.com/watch?v=abc&q=https%3A%2F%2Fexample.org%2F")))
        // Off: the redirector loads as it is.
        XCTAssertNil(clean("https://l.facebook.com/l.php?u=https%3A%2F%2Fexample.org%2F", from: nil,
                           LinkCleaning.Options(stripParameters: true, debounce: false, deAmp: false)))
    }

    func testNestedRedirectorsUnwrap() {
        // Google → Facebook → Outlook SafeLinks → destination with a click id.
        let inner = "https://example.org/a?fbclid=1&k=2"
        let safe = "https://eur01.safelinks.protection.outlook.com/?url=" + inner.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let fb = "https://l.facebook.com/l.php?u=" + safe.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let google = "https://www.google.com/url?q=" + fb.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        XCTAssertEqual(clean(google, from: "www.google.com"), "https://example.org/a?k=2")

        // At most four hops are unwrapped.
        var link = "https://example.org/end"
        for _ in 0..<5 {
            link = "https://l.facebook.com/l.php?u=" + "https://www.google.com/url?q=\(link.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)"
                .addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        }
        let unwrapped = clean(link, from: nil, LinkCleaning.Options(stripParameters: false, debounce: true, deAmp: false))
        XCTAssertNotNil(unwrapped)
        XCTAssertNotEqual(unwrapped, "https://example.org/end")
    }

    // MARK: AMP

    func testDeAmp() {
        XCTAssertEqual(LinkCleaning.deAmped(u("https://www.google.com/amp/s/www.example.com/news/story.amp"))?.absoluteString,
                       "https://www.example.com/news/story.amp")
        XCTAssertEqual(LinkCleaning.deAmped(u("https://www.google.com/amp/www.example.com/story"))?.absoluteString,
                       "http://www.example.com/story")
        XCTAssertEqual(LinkCleaning.deAmped(u("https://www.google.co.uk/amp/s/example.co.uk/a"))?.absoluteString,
                       "https://example.co.uk/a")
        XCTAssertEqual(LinkCleaning.deAmped(u("https://www-example-com.cdn.ampproject.org/c/s/www.example.com/story?usqp=mq331AQ&amp_js_v=0.1&page=2"))?.absoluteString,
                       "https://www.example.com/story?page=2")
        XCTAssertEqual(LinkCleaning.deAmped(u("https://www-example-com.cdn.ampproject.org/v/s/www.example.com/story?amp_js_v=a6&outputType=amp"))?.absoluteString,
                       "https://www.example.com/story")
        // Not AMP copies.
        XCTAssertNil(LinkCleaning.deAmped(u("https://www.google.com/search?q=amp")))
        XCTAssertNil(LinkCleaning.deAmped(u("https://www.google.com/amp/")))
        XCTAssertNil(LinkCleaning.deAmped(u("https://www.google.com/amp/s/localhost/x")))
        XCTAssertNil(LinkCleaning.deAmped(u("https://cdn.ampproject.org/v0.js")))
        XCTAssertNil(LinkCleaning.deAmped(u("http://www.google.com/amp/s/example.com/a")))
        XCTAssertNil(LinkCleaning.deAmped(u("https://example.com/amp/s/example.org/a")))
        // Through clean(), and only with the setting on.
        XCTAssertEqual(clean("https://www.google.com/amp/s/example.com/a?fbclid=1", from: "www.google.com"), "https://example.com/a")
        XCTAssertNil(clean("https://www.google.com/amp/s/example.com/a", from: nil,
                           LinkCleaning.Options(stripParameters: true, debounce: true, deAmp: false)))
    }

    func testAmpCanonicalTarget() {
        let page = u("https://amp.example.com/story")
        XCTAssertEqual(LinkCleaning.ampCanonicalTarget(page: page, canonical: "https://www.example.com/story")?.absoluteString,
                       "https://www.example.com/story")
        XCTAssertNil(LinkCleaning.ampCanonicalTarget(page: page, canonical: "https://amp.example.com/other"))
        XCTAssertNil(LinkCleaning.ampCanonicalTarget(page: page, canonical: ""))
        XCTAssertNil(LinkCleaning.ampCanonicalTarget(page: page, canonical: nil))
        XCTAssertNil(LinkCleaning.ampCanonicalTarget(page: page, canonical: "javascript:alert(1)"))
    }
}
