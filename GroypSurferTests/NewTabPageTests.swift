import XCTest
@testable import GroypSurfer

@MainActor
final class NewTabPageTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = utc
        return c
    }

    // MARK: Search box routing

    func testBlankTextDoesNothing() {
        XCTAssertNil(NewTabRoute.route("", askAssistant: false))
        XCTAssertNil(NewTabRoute.route("   \n", askAssistant: true))
    }

    func testReturnGoesToTheAddressBarLogicByDefault() {
        XCTAssertEqual(NewTabRoute.route("  example.com ", askAssistant: false), .address("example.com"))
        XCTAssertEqual(NewTabRoute.route("~/Desktop/page.html", askAssistant: false), .address("~/Desktop/page.html"))
    }

    func testAskAssistantSendsEverythingToTheAssistant() {
        XCTAssertEqual(NewTabRoute.route("what is webkit", askAssistant: true), .assistant("what is webkit"))
        XCTAssertEqual(NewTabRoute.route("example.com", askAssistant: true), .assistant("example.com"))
    }

    // MARK: Clock

    func testClockIsHourAndMinuteOnly() {
        let date = Date(timeIntervalSince1970: 1_765_921_260) // 2025-12-16 21:41 UTC
        let us = StartClock.text(date, timeZone: utc, locale: Locale(identifier: "en_US"))
        XCTAssertTrue(us.hasPrefix("9:41"), us)
        XCTAssertTrue(us.hasSuffix("PM"), us)
        XCTAssertFalse(us.contains(":00"), us) // no seconds
        XCTAssertEqual(StartClock.text(date, timeZone: utc, locale: Locale(identifier: "en_GB")), "21:41")
    }

    // MARK: Recent

    private func entry(_ url: String, _ title: String, minutesAgo: Double, now: Date) -> HistoryEntry {
        HistoryEntry(url: URL(string: url)!, title: title, visitCount: 1, lastVisit: now.addingTimeInterval(-minutesAgo * 60))
    }

    func testRecentsAreNewestFirstWebPagesOnly() {
        let now = Date()
        let picked = StartRecents.pick([
            entry("https://a.com/", "A", minutesAgo: 30, now: now),
            entry("groyp://settings", "Settings", minutesAgo: 1, now: now),
            entry("file:///Users/me/page.html", "Local", minutesAgo: 2, now: now),
            entry("about:blank", "", minutesAgo: 3, now: now),
            entry("https://b.com/x", "B", minutesAgo: 5, now: now),
        ])
        XCTAssertEqual(picked.map(\.title), ["B", "A"])
    }

    func testRecentsSkipDuplicates() {
        let now = Date()
        let picked = StartRecents.pick([
            entry("https://www.github.com/", "GitHub", minutesAgo: 1, now: now),
            entry("http://github.com", "GitHub home", minutesAgo: 2, now: now),
            entry("https://github.com/#top", "Top", minutesAgo: 3, now: now),
            entry("https://x.com/home", "Home / X", minutesAgo: 4, now: now),
            entry("https://x.com/home?ref=1", "Home / X", minutesAgo: 5, now: now),
            entry("https://x.com/other", "Other", minutesAgo: 6, now: now),
        ])
        XCTAssertEqual(picked.map(\.title), ["GitHub", "Home / X", "Other"])
    }

    func testRecentsStopAtTheLimit() {
        let now = Date()
        let many = (0..<20).map { entry("https://site\($0).com/", "Site \($0)", minutesAgo: Double($0), now: now) }
        XCTAssertEqual(StartRecents.pick(many).count, StartRecents.limit)
        XCTAssertEqual(StartRecents.pick(many).first?.title, "Site 0")
        XCTAssertTrue(StartRecents.pick([]).isEmpty)
    }

    func testRecentRowTextFallsBackToTheDomain() {
        let e = HistoryEntry(url: URL(string: "https://www.example.com/a")!, title: "  ", visitCount: 1, lastVisit: Date())
        XCTAssertEqual(StartRecents.domain(e.url), "example.com")
        XCTAssertEqual(StartRecents.title(e), "example.com")
    }

    func testTimeAgo() {
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 21, minute: 0))!
        func ago(_ minutes: Double) -> String {
            StartRecents.ago(now.addingTimeInterval(-minutes * 60), now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
        }
        XCTAssertEqual(ago(0.2), "Just now")
        XCTAssertEqual(ago(12), "12 min ago")
        XCTAssertEqual(ago(60), "1 hr ago")
        XCTAssertEqual(ago(60 * 5), "5 hr ago")
        XCTAssertEqual(ago(60 * 22), "Yesterday")
        XCTAssertEqual(ago(60 * 24 * 3), "3 days ago")
        XCTAssertEqual(ago(60 * 24 * 30), "Nov 16, 2026")
        // A date ahead of now (clock change) reads as just now, never negative.
        XCTAssertEqual(ago(-5), "Just now")
    }

    // MARK: Shortcut grid

    func testGridRowsAreBalanced() {
        // 12 shortcuts and the add tile.
        let small = ShortcutGridMetrics(count: 13, size: .small, maxWidth: 720)
        XCTAssertEqual(small.columns, 7)
        XCTAssertEqual(small.rows, 2)
        let large = ShortcutGridMetrics(count: 13, size: .large, maxWidth: 720)
        XCTAssertEqual(large.rows, 3)
        XCTAssertLessThanOrEqual(large.size.width, 720)
        let few = ShortcutGridMetrics(count: 3, size: .medium, maxWidth: 720)
        XCTAssertEqual(few.columns, 3)
        XCTAssertEqual(few.rows, 1)
    }

    func testGridFitsItsWidth() {
        for size in ShortcutSize.allCases {
            for count in 1...13 {
                let m = ShortcutGridMetrics(count: count, size: size, maxWidth: 720)
                XCTAssertLessThanOrEqual(m.size.width, 720, "\(size) \(count)")
                XCTAssertLessThanOrEqual(m.columns, ShortcutGridMetrics.maxColumns)
                for i in 0..<count {
                    XCTAssertGreaterThanOrEqual(m.frame(i).minX, 0)
                    XCTAssertLessThanOrEqual(m.frame(i).maxX, m.size.width + 0.5)
                    XCTAssertLessThanOrEqual(m.frame(i).maxY, m.size.height + 0.5)
                }
            }
        }
    }

    func testTilesUseTheSizeSetting() {
        XCTAssertLessThan(ShortcutGridMetrics(count: 4, size: .small, maxWidth: 720).item.width,
                          ShortcutGridMetrics(count: 4, size: .medium, maxWidth: 720).item.width)
        XCTAssertLessThan(ShortcutGridMetrics(count: 4, size: .medium, maxWidth: 720).item.width,
                          ShortcutGridMetrics(count: 4, size: .large, maxWidth: 720).item.width)
        XCTAssertGreaterThan(ShortcutGridMetrics(count: 4, size: .large, maxWidth: 720).item.width, ShortcutSize.large.tile)
    }

    func testLastRowIsCentered() {
        // 5 tiles in rows of 3 and 2: the second row sits half a slot in.
        let m = ShortcutGridMetrics(count: 5, size: .large, maxWidth: 400)
        XCTAssertEqual(m.columns, 3)
        let step = m.item.width + m.spacing.width
        XCTAssertEqual(m.frame(3).minX, step / 2, accuracy: 0.01)
        XCTAssertEqual(m.frame(4).minX, step * 1.5, accuracy: 0.01)
        XCTAssertEqual(m.frame(3).minY, m.item.height + m.spacing.height, accuracy: 0.01)
    }

    func testIndexUnderThePointer() {
        let m = ShortcutGridMetrics(count: 5, size: .medium, maxWidth: 720)
        XCTAssertEqual(m.index(at: CGPoint(x: m.frame(2).midX, y: m.frame(2).midY), among: 4), 2)
        // In the gap between two tiles: one of the neighbors, never nothing.
        let gap = CGPoint(x: m.frame(0).maxX + m.spacing.width / 4, y: m.frame(0).midY)
        XCTAssertEqual(m.index(at: gap, among: 4), 0)
        // The add tile's slot is not a drop target.
        XCTAssertNil(m.index(at: CGPoint(x: m.frame(4).midX, y: m.frame(4).midY), among: 4))
        XCTAssertNil(m.index(at: CGPoint(x: -100, y: -100), among: 4))
        XCTAssertNil(m.index(at: CGPoint(x: CGFloat.nan, y: 0), among: 4))
    }

    func testEmptyGrid() {
        let m = ShortcutGridMetrics(count: 0, size: .medium, maxWidth: 720)
        XCTAssertEqual(m.size, .zero)
        XCTAssertNil(m.index(at: .zero, among: 0))
    }

    // MARK: Engines

    func testEveryEngineHasAnHTTPSHomePage() {
        for engine in SearchEngine.allCases {
            XCTAssertEqual(engine.homeURL.scheme, "https", engine.label)
        }
        XCTAssertEqual(SearchEngine.default, .duckDuckGo)
    }
}

final class IconToneTests: XCTestCase {
    private func image(_ draw: (CGContext) -> Void) -> CGImage {
        let ctx = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(ctx)
        return ctx.makeImage()!
    }

    func testDarkMarkOnClearGetsAPlate() {
        let mark = image { $0.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1)); $0.fillEllipse(in: CGRect(x: 4, y: 4, width: 24, height: 24)) }
        XCTAssertTrue(IconTone.needsLightPlate(mark))
    }

    func testOpaqueOrLightIconsDoNot() {
        let opaqueDark = image { $0.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 32, height: 32)) }
        XCTAssertFalse(IconTone.needsLightPlate(opaqueDark))
        let lightMark = image { $0.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); $0.fillEllipse(in: CGRect(x: 4, y: 4, width: 24, height: 24)) }
        XCTAssertFalse(IconTone.needsLightPlate(lightMark))
        let red = image { $0.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); $0.fillEllipse(in: CGRect(x: 4, y: 4, width: 24, height: 24)) }
        XCTAssertFalse(IconTone.needsLightPlate(red))
        XCTAssertFalse(IconTone.needsLightPlate(image { _ in }))
    }
}
