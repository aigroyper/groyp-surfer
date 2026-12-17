import AppKit
import SwiftUI
import XCTest
@testable import GroypSurfer

/// The ⋮ browser menu and the `groyp://settings` address.
@MainActor
final class BrowserMenuTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "groyp.tests.browser-menu"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func makeStore() -> TabStore {
        let settings = BrowserSettings(defaults: defaults)
        settings.blockYouTubeAds = false
        settings.blockPrimeVideoAds = false
        return TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, settings: settings)
    }

    // MARK: Parsing

    func testSettingsAddressesParse() {
        XCTAssertEqual(InternalPage(url: URL(string: "groyp://settings")!), .settings(.general))
        XCTAssertEqual(InternalPage(url: URL(string: "groyp://settings/")!), .settings(.general))
        XCTAssertEqual(InternalPage(url: URL(string: "GROYP://Settings/General")!), .settings(.general))
        XCTAssertEqual(InternalPage(url: URL(string: "groyp://settings/new-tab")!), .settings(.newTab))
        XCTAssertNil(InternalPage(url: URL(string: "groyp://settings/nope")!))
        XCTAssertNil(InternalPage(url: URL(string: "groyp://settings/new-tab/extra")!))
        XCTAssertEqual(InternalPage(url: URL(string: "groyp://history")!), .history)
        XCTAssertEqual(InternalPage(url: URL(string: "groyp://downloads/")!), .downloads)
        XCTAssertNil(InternalPage(url: URL(string: "groyp://history/extra")!))
        XCTAssertNil(InternalPage(url: URL(string: "groyp://flags")!))
        XCTAssertNil(InternalPage(url: URL(string: "https://settings")!))
    }

    func testEveryPageRoundTripsThroughItsURL() {
        for page in SettingsTab.allCases.map(InternalPage.settings) + [.history, .downloads, .bookmarks] {
            XCTAssertEqual(InternalPage(url: page.url), page)
        }
        XCTAssertEqual(InternalPage.settings(.general).url.absoluteString, "groyp://settings")
    }

    func testAddressBarAcceptsOnlyKnownGroypSurferPages() {
        XCTAssertEqual(InputClassifier.classify("groyp://settings"), .navigate(URL(string: "groyp://settings")!))
        XCTAssertEqual(InputClassifier.classify("  groyp://settings/new-tab "),
                       .navigate(URL(string: "groyp://settings/new-tab")!))
        guard case .rejected = InputClassifier.classify("groyp://nowhere") else {
            return XCTFail("unknown groyp:// page should be rejected")
        }
        guard case .rejected = InputClassifier.classify("groyp://settings/nope") else {
            return XCTFail("unknown settings section should be rejected")
        }
    }

    // MARK: Old parallax:// addresses

    /// Pages were `parallax://` before the rename. History, bookmarks and typing still reach them.
    func testOldParallaxAddressesOpenTheSamePages() {
        let pages: [InternalPage] = SettingsTab.allCases.map(InternalPage.settings)
            + [.history, .downloads, .bookmarks, .profiles, .taskManager, .assistant, .extensions, .notes]
        for page in pages {
            let old = page.url.absoluteString.replacingOccurrences(of: "groyp://", with: "parallax://")
            XCTAssertTrue(page.url.absoluteString.hasPrefix("groyp://"))
            XCTAssertEqual(InternalPage(url: URL(string: old)!), page, old)
        }
        XCTAssertEqual(InternalPage(url: URL(string: "PARALLAX://Settings/General")!), .settings(.general))
        XCTAssertNil(InternalPage(url: URL(string: "parallax://settings/nope")!))
        XCTAssertNil(InternalPage(url: URL(string: "parallax://flags")!))
    }

    func testTypedParallaxAddressNavigatesToItsGroypAddress() {
        XCTAssertEqual(InputClassifier.classify("parallax://settings/privacy"),
                       .navigate(URL(string: "groyp://settings/privacy")!))
        XCTAssertEqual(InputClassifier.classify(" PARALLAX://history "), .navigate(URL(string: "groyp://history")!))
        guard case .rejected = InputClassifier.classify("parallax://nowhere") else {
            return XCTFail("unknown parallax:// page should be rejected")
        }
    }

    func testOldParallaxAddressOpensThePageWithItsNewAddress() {
        let store = makeStore()
        let tab = store.selectedTab!
        store.submitAddress("parallax://settings/shields")
        XCTAssertEqual(store.internalPage, .settings(.privacy))
        XCTAssertEqual(store.internalPage?.url.absoluteString, "groyp://settings/privacy")
        XCTAssertNil(tab.requestedURL, "parallax:// must never reach WebKit")

        // A history entry or bookmark saved with the old address.
        store.navigateSelected(to: URL(string: "parallax://history")!)
        XCTAssertEqual(store.internalPage, .history)
        XCTAssertEqual(store.internalPage?.url.absoluteString, "groyp://history")
        XCTAssertNil(tab.requestedURL)
    }

    // MARK: Store

    func testTypingSettingsAddressOpensSettingsWithoutLoadingThePage() {
        let store = makeStore()
        let tab = store.selectedTab!
        store.submitAddress("groyp://settings/new-tab")
        XCTAssertTrue(store.isSettingsVisible)
        XCTAssertEqual(store.settingsTab, .newTab)
        XCTAssertEqual(store.internalPage, .settings(.newTab))
        XCTAssertNil(tab.requestedURL, "groyp:// must never reach WebKit")

        store.settingsTab = .general
        XCTAssertEqual(store.internalPage?.url.absoluteString, "groyp://settings")
    }

    func testNavigatingAwayFromSettingsClosesIt() {
        let store = makeStore()
        store.submitAddress("groyp://settings")
        XCTAssertTrue(store.isSettingsVisible)
        store.submitAddress("https://example.com")
        XCTAssertFalse(store.isSettingsVisible)
        XCTAssertNil(store.internalPage)
    }

    // MARK: Settings tab

    func testSettingsOpensInItsOwnTabAndIsReused() {
        let store = makeStore()
        let page = store.newTab(url: URL(string: "https://example.com")!, focusAddressBar: false)
        XCTAssertFalse(page.isStartPage)
        let before = store.tabs.count

        store.showSettings()
        XCTAssertEqual(store.tabs.count, before + 1, "a page tab is not covered; Settings gets a new tab")
        let settingsTab = store.selectedTab!
        XCTAssertEqual(settingsTab.internalPage, .settings(.general))
        XCTAssertEqual(settingsTab.displayTitle, "Settings")
        XCTAssertNil(page.internalPage)

        store.select(page)
        XCTAssertFalse(store.isSettingsVisible, "Settings belongs to its tab, not the window")
        XCTAssertNil(store.internalPage)

        store.showSettings(.newTab)
        XCTAssertEqual(store.tabs.count, before + 1, "the open Settings tab is reused")
        XCTAssertTrue(store.selectedTab === settingsTab)
        XCTAssertEqual(store.internalPage, .settings(.newTab))
    }

    func testSettingsUsesABlankNewTab() {
        let store = makeStore()
        XCTAssertTrue(store.selectedTab!.isStartPage)
        store.showSettings()
        XCTAssertEqual(store.tabs.count, 1)
        XCTAssertTrue(store.isSettingsVisible)
    }

    func testTypedAddressTurnsTheSelectedTabIntoSettings() {
        let store = makeStore()
        let page = store.newTab(url: URL(string: "https://example.com")!, focusAddressBar: false)
        let before = store.tabs.count
        store.submitAddress("groyp://settings")
        XCTAssertEqual(store.tabs.count, before)
        XCTAssertNotNil(page.internalPage)

        store.hideSettings()
        XCTAssertNil(page.internalPage)
        XCTAssertEqual(page.displayURL?.host(), "example.com", "the page under Settings stayed")
    }

    func testClosingTheLastTabWhileItShowsSettingsClosesTheWindow() {
        let store = makeStore()
        var closed = false
        store.onCloseLastTab = { closed = true }
        store.showSettings()
        store.closeSelected()
        XCTAssertTrue(closed, "like Chrome, the only tab's window closes even on a settings page")
    }

    func testHistoryAndDownloadsOpenInTheirOwnReusedTabs() {
        let store = makeStore()
        store.newTab(url: URL(string: "https://example.com")!, focusAddressBar: false)
        let before = store.tabs.count

        store.showDownloads()
        XCTAssertEqual(store.tabs.count, before + 1)
        let downloadsTab = store.selectedTab!
        XCTAssertEqual(downloadsTab.internalPage, .downloads)
        XCTAssertEqual(downloadsTab.displayTitle, "Downloads")
        XCTAssertEqual(store.internalPage?.url.absoluteString, "groyp://downloads")
        XCTAssertFalse(store.isSettingsVisible)

        store.showSettings()
        XCTAssertEqual(store.tabs.count, before + 2, "Settings does not take over the Downloads tab")
        store.showDownloads()
        XCTAssertTrue(store.selectedTab === downloadsTab)
        XCTAssertEqual(store.tabs.count, before + 2)
    }

    func testPrivateWindowsHaveNoHistoryPage() {
        let store = makeStore()
        if store.history == nil {
            store.showHistory()
            XCTAssertNil(store.selectedTab?.internalPage)
        }
        store.submitAddress("groyp://history")
        XCTAssertEqual(store.selectedTab?.internalPage, .history, "typed address still shows the page (with a note)")
    }

    // MARK: Menu

    func testMenuPanelRendersOnStartPage() {
        let store = makeStore()
        let host = NSHostingView(rootView: BrowserMenuPanel(store: store, tab: store.selectedTab!) {})
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(host.fittingSize.height, 200)
        XCTAssertEqual(host.fittingSize.width, 304, accuracy: 1)
    }

    func testEverySubmenuRenders() {
        let store = makeStore()
        let pages: [BrowserMenuPage] = [.tabs, .history, .moreTools, .findAndEdit, .saveAndShare, .help]
        for page in pages {
            let host = NSHostingView(rootView: BrowserMenuPanel(store: store, tab: store.selectedTab!, close: {}, page: page))
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.height, 80, "\(page) is empty")
            XCTAssertEqual(host.fittingSize.width, 304, accuracy: 1)
        }
    }

    func testNestedSubmenusGoBackToMoreTools() {
        XCTAssertEqual(BrowserMenuPage.findAndEdit.parent, .moreTools)
        XCTAssertEqual(BrowserMenuPage.saveAndShare.parent, .moreTools)
        XCTAssertEqual(BrowserMenuPage.moreTools.parent, .main)
        XCTAssertEqual(BrowserMenuPage.help.parent, .main)
    }

    // MARK: Name Window

    func testNamingAWindowSetsItsTitleAndEmptyClearsIt() {
        let store = makeStore()
        store.setWindowName("  Research  ")
        XCTAssertEqual(store.windowName, "Research")
        XCTAssertEqual(AppModel.windowTitle(for: store), "Research")
        store.setWindowName("   ")
        XCTAssertNil(store.windowName)
        XCTAssertTrue(AppModel.windowTitle(for: store).hasPrefix("Groyp Surfer"))
    }

    // MARK: Window size

    func testDefaultWindowFillsMostOfTheScreenCentered() {
        let visible = NSRect(x: 0, y: 25, width: 1408, height: 826)
        let frame = WindowSizing.defaultFrame(in: visible)
        XCTAssertGreaterThan(frame.width, 1250)
        XCTAssertGreaterThan(frame.height, 750)
        XCTAssertTrue(visible.contains(frame))
        XCTAssertEqual(frame.midX, visible.midX, accuracy: 1)
        XCTAssertEqual(frame.midY, visible.midY, accuracy: 1)
    }

    func testDefaultWindowIsCappedOnHugeScreensAndFitsSmallOnes() {
        let huge = WindowSizing.defaultFrame(in: NSRect(x: 0, y: 0, width: 5120, height: 2880))
        XCTAssertEqual(huge.size, WindowSizing.maxSize)
        let small = NSRect(x: 0, y: 0, width: 700, height: 450)
        XCTAssertTrue(small.contains(WindowSizing.defaultFrame(in: small)))
    }

    func testSavedFrameIsDetectedByAutosaveName() {
        let name = WindowSizing.autosaveName(for: .personal)
        XCTAssertFalse(WindowSizing.hasSavedFrame(named: name, defaults: defaults))
        defaults.set("10 10 900 700 0 0 1408 851 ", forKey: "NSWindow Frame \(name)")
        XCTAssertTrue(WindowSizing.hasSavedFrame(named: name, defaults: defaults))
    }
}
