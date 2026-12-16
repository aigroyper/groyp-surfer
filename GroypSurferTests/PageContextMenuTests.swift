import AppKit
import XCTest
@testable import GroypSurfer

/// Chrome-style right-click menu, link hover, View Source, and the Back/Forward history menu.
@MainActor
final class PageContextMenuTests: XCTestCase {
    private let link = URL(string: "https://example.com/a")!
    private let image = URL(string: "https://example.com/i.png")!

    private func hit(link: URL? = nil, image: URL? = nil, selection: String = "", video: Bool = false,
                     text: String = "", editable: Bool = false) -> LinkContext.Hit {
        LinkContext.Hit(link: link, image: image, selection: selection, video: video, linkText: text, editable: editable)
    }

    private func native(_ id: String, _ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.identifier = NSUserInterfaceItemIdentifier(id)
        return item
    }

    private func ours(_ title: String) -> NSMenuItem { NSMenuItem(title: title, action: nil, keyEquivalent: "") }

    private func titles(_ items: [NSMenuItem]) -> [String] { items.map { $0.isSeparatorItem ? "—" : $0.title } }

    // MARK: Sections

    func testPageGetsChromePageMenu() {
        let sections = PageContextMenu.sections(for: hit(), inPrivateWindow: false)
        XCTAssertEqual(sections, [[.back, .forward, .reload], [.savePage, .print], [.viewSource]])
    }

    func testLinkGetsOpenAndCopySections() {
        let sections = PageContextMenu.sections(for: hit(link: link, text: "Read more"), inPrivateWindow: false)
        XCTAssertEqual(sections, [[.openLinkInTab, .openLinkInWindow, .openLinkInPrivateWindow],
                                  [.saveLink, .copyLink, .copyLinkText]])
    }

    func testPrivateWindowHidesOpenInPrivateWindowAndEmptyLinkTextHidesCopyText() {
        let sections = PageContextMenu.sections(for: hit(link: link), inPrivateWindow: true)
        XCTAssertEqual(sections, [[.openLinkInTab, .openLinkInWindow], [.saveLink, .copyLink]])
    }

    func testLinkedImageGetsBothSectionsAndNoPageItems() {
        let sections = PageContextMenu.sections(for: hit(link: link, image: image), inPrivateWindow: false).joined()
        XCTAssertTrue(sections.contains(.openImage))
        XCTAssertTrue(sections.contains(.saveLink))
        XCTAssertFalse(sections.contains(.back))
    }

    func testSelectionGetsCopyAndSearchButEditableFieldDoesNot() {
        XCTAssertEqual(PageContextMenu.sections(for: hit(selection: "hello"), inPrivateWindow: false),
                       [[.copy, .searchSelection]])
        XCTAssertEqual(PageContextMenu.sections(for: hit(selection: "hello", editable: true), inPrivateWindow: false), [])
    }

    // MARK: Compose

    func testComposeReplacesWebKitItemsAndPutsInspectLast() {
        let webKit = [
            native("WKMenuItemIdentifierOpenLinkInNewWindow", "Open Link in New Window"),
            native("WKMenuItemIdentifierDownloadLinkedFile", "Download Linked File"),
            native("WKMenuItemIdentifierCopyLink", "Copy Link"),
            .separator(),
            native("WKMenuItemIdentifierInspectElement", "Inspect Element"),
            .separator(),
            native("WKMenuItemIdentifierLookUp", "Look Up “x”"),
            native("WKMenuItemIdentifierSearchWeb", "Search with Google"),
        ]
        let items = PageContextMenu.compose(native: webKit, ours: [[ours("Open Link in New Tab")], [ours("Copy Link Address")]],
                                            editable: false, replacesCopy: false)
        XCTAssertEqual(titles(items), ["Open Link in New Tab", "—", "Copy Link Address", "—", "Look Up “x”", "—", "Inspect Element"])
    }

    func testComposeKeepsTextFieldItemsFirst() {
        let webKit = [native("", "Cut"), native("WKMenuItemIdentifierCopy", "Copy"), native("WKMenuItemIdentifierPaste", "Paste"),
                      .separator(), native("WKMenuItemIdentifierInspectElement", "Inspect Element")]
        let items = PageContextMenu.compose(native: webKit, ours: [], editable: true, replacesCopy: false)
        XCTAssertEqual(titles(items), ["Cut", "Copy", "Paste", "—", "Inspect Element"])
    }

    func testComposeDropsWebKitCopyWhenGroypSurferHasOne() {
        let webKit = [native("WKMenuItemIdentifierCopy", "Copy"), native("WKMenuItemIdentifierSearchWeb", "Search with Google")]
        let items = PageContextMenu.compose(native: webKit, ours: [[ours("Copy"), ours("Search the Web")]],
                                            editable: false, replacesCopy: true)
        XCTAssertEqual(titles(items), ["Copy", "Search the Web"])
    }

    func testTidyRemovesStraySeparators() {
        let items = PageContextMenu.tidy([.separator(), ours("A"), .separator(), .separator(), ours("B"), .separator()])
        XCTAssertEqual(titles(items), ["A", "—", "B"])
    }

    // MARK: Hit parsing

    func testHitParsingKeepsOnlyWebLinksAndTrimsText() {
        let parsed = LinkContext.hit(from: ["type": "context", "href": "https://example.com/a", "text": "  Read more ",
                                            "selection": "", "editable": false])
        XCTAssertEqual(parsed?.link, link)
        XCTAssertEqual(parsed?.linkText, "Read more")
        let unsafe = LinkContext.hit(from: ["type": "context", "href": "javascript:alert(1)", "text": "x"])
        XCTAssertNil(unsafe?.link)
        XCTAssertEqual(unsafe?.linkText, "")
        XCTAssertTrue(unsafe?.isPage == true)
    }

    func testHoverMessagesAreNotContextHits() {
        XCTAssertNil(LinkContext.hit(from: ["type": "hover", "href": "https://example.com"]))
        XCTAssertEqual(LinkContext.hoverText(from: ["type": "hover", "href": "https://example.com"]), "https://example.com")
        XCTAssertNil(LinkContext.hoverText(from: ["type": "hover", "href": ""]))
    }

    func testStatusBubbleShortensLikeChrome() {
        XCTAssertEqual(LinkStatusBubble.display("https://example.com/"), "example.com")
        XCTAssertEqual(LinkStatusBubble.display("https://example.com/a%20b"), "example.com/a b")
        XCTAssertEqual(LinkStatusBubble.display("http://example.com/"), "http://example.com/")
    }

    // MARK: View Source

    func testViewSourceEscapesEverythingAndNumbersLines() {
        let html = ViewSource.html(source: "<script>alert('x')</script>\n<p>&</p>", pageURL: link)
        XCTAssertFalse(html.contains("<script>alert"))
        XCTAssertTrue(html.contains("&lt;script&gt;alert(&#39;x&#39;)&lt;/script&gt;"))
        XCTAssertTrue(html.contains("&lt;p&gt;&amp;&lt;/p&gt;"))
        XCTAssertTrue(html.contains("<td class=\"n\">2</td>"))
        XCTAssertTrue(html.contains("default-src 'none'"))
        XCTAssertTrue(html.contains("<title>view-source:https://example.com/a</title>"))
    }

    func testViewSourceReadsMainResourceFromArchive() throws {
        let archive: [String: Any] = ["WebMainResource": [
            "WebResourceData": Data("caf\u{E9}".utf8),
            "WebResourceTextEncodingName": "UTF-8",
        ]]
        let data = try PropertyListSerialization.data(fromPropertyList: archive, format: .binary, options: 0)
        XCTAssertEqual(ViewSource.mainResourceText(fromArchive: data), "caf\u{E9}")
        XCTAssertNil(ViewSource.mainResourceText(fromArchive: Data("nope".utf8)))
    }

    func testViewSourceHonoursDeclaredEncoding() {
        let latin1 = Data([0x63, 0x61, 0x66, 0xE9])
        XCTAssertEqual(ViewSource.text(from: latin1, encodingName: "ISO-8859-1"), "caf\u{E9}")
    }

    // MARK: History menu

    func testHistoryMenuLabelFallsBackToHostAndTruncates() {
        let untitled = BrowserTab.HistoryMenuEntry(delta: -1, title: " ", url: link)
        XCTAssertEqual(HistoryButtonMenu.label(for: untitled), "example.com")
        let long = BrowserTab.HistoryMenuEntry(delta: -2, title: String(repeating: "a", count: 80), url: link)
        XCTAssertEqual(HistoryButtonMenu.label(for: long).count, 61)
    }
}
