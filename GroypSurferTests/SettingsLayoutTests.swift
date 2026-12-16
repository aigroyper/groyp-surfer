import XCTest
@testable import GroypSurfer

/// The settings sidebar's groups and pages, and the About page's update status.
final class SettingsLayoutTests: XCTestCase {
    func testEveryPageIsInOneGroupInSidebarOrder() {
        let grouped = SettingsTab.Group.allCases.flatMap(\.tabs)
        XCTAssertEqual(grouped, SettingsTab.allCases, "groups list every page once, in order")
        XCTAssertEqual(SettingsTab.Group.protection.tabs, [.shields, .privacy, .security, .sites, .tor])
        XCTAssertEqual(SettingsTab.allCases.last, .about)
    }

    func testEveryPageHasItsOwnAddress() {
        let slugs = SettingsTab.allCases.map(\.slug)
        XCTAssertEqual(Set(slugs).count, slugs.count)
        for tab in SettingsTab.allCases {
            XCTAssertEqual(InternalPage(url: InternalPage.settings(tab).url), .settings(tab), tab.slug)
        }
        XCTAssertEqual(InternalPage(url: URL(string: "groyp://settings/about")!), .settings(.about))
    }

    func testPageNamesForAutomationStayTheSame() {
        // `settingspage:<name>` and saved state use these.
        for name in ["general", "appearance", "newTab", "privacy", "shields", "security", "autofill", "performance"] {
            XCTAssertNotNil(SettingsTab(rawValue: name), name)
        }
    }

    func testSourceComparison() {
        XCTAssertEqual(SelfUpdater.compare(installed: "138", source: "138"), .upToDate)
        XCTAssertEqual(SelfUpdater.compare(installed: "138", source: "141"), .newChanges(3))
        XCTAssertEqual(SelfUpdater.compare(installed: "138", source: "139.1"), .newChanges(1))
        XCTAssertEqual(SelfUpdater.compare(installed: "138", source: "138.1"), .uncommitted)
        XCTAssertEqual(SelfUpdater.compare(installed: "138.1", source: "138.1"), .upToDate)
        XCTAssertEqual(SelfUpdater.compare(installed: "140", source: "138"), .upToDate, "built from a newer checkout")
        XCTAssertEqual(SelfUpdater.compare(installed: "138", source: nil), .unknown)
        XCTAssertEqual(SelfUpdater.compare(installed: "?", source: "138"), .unknown)
    }

    func testBuildStepLines() {
        XCTAssertEqual(SelfUpdater.stepText("STEP Compiling BrowserTab.swift"), "Compiling BrowserTab.swift")
        XCTAssertEqual(SelfUpdater.stepText("Build succeeded."), "Build succeeded.")
    }

    func testTurningSecurityOffKeepsCookieBanners() {
        var measures = SecurityMeasures()
        measures.rejectCookieBanners = true
        measures.httpsOnly = true
        measures.blockDownloads = true
        XCTAssertEqual(measures.protectionsOn, 2)
        XCTAssertEqual(SecurityMeasures.protectionCount, 9)
        measures.turnOffProtections()
        XCTAssertEqual(measures.protectionsOn, 0)
        XCTAssertTrue(measures.rejectCookieBanners, "cookie banners are a Shields setting now")
    }
}
