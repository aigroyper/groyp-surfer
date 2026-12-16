import AppKit
import PDFKit
import WebKit
import XCTest
@testable import GroypSurfer

@MainActor
final class PrintPreviewTests: XCTestCase {

    // MARK: Page ranges

    func testPageRangesParseLikeChrome() {
        XCTAssertEqual(PageRange.parse("", pageCount: 4), [1, 2, 3, 4])
        XCTAssertEqual(PageRange.parse("2", pageCount: 4), [2])
        XCTAssertEqual(PageRange.parse(" 1-2, 4 ", pageCount: 4), [1, 2, 4])
        XCTAssertEqual(PageRange.parse("3-", pageCount: 5), [3, 4, 5])
        XCTAssertEqual(PageRange.parse("2-3,3,2", pageCount: 5), [2, 3], "overlaps collapse")
        XCTAssertNil(PageRange.parse("0", pageCount: 4))
        XCTAssertNil(PageRange.parse("5", pageCount: 4))
        XCTAssertNil(PageRange.parse("3-2", pageCount: 4))
        XCTAssertNil(PageRange.parse("a", pageCount: 4))
        XCTAssertNil(PageRange.parse("1-2-3", pageCount: 4))
    }

    // MARK: Options

    func testLayoutSwapsThePaperAndPrintInfoCarriesTheChoices() {
        var options = PrintOptions()
        options.paper = .letter
        options.layout = .landscape
        options.margins = .none
        options.scale = 500
        XCTAssertEqual(options.pageSize, NSSize(width: 792, height: 612))
        let info = options.layoutPrintInfo(savingTo: URL(fileURLWithPath: "/tmp/x.pdf"))
        XCTAssertEqual(info.paperSize, NSSize(width: 792, height: 612))
        XCTAssertEqual(info.topMargin, 0)
        XCTAssertEqual(info.scalingFactor, 2, "scale is clamped to 200%")
        XCTAssertEqual(info.jobDisposition, .save)
    }

    // MARK: Composing

    private func samplePDF(pages: Int) -> CGPDFDocument {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        for _ in 0..<pages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 100, y: 100, width: 200, height: 200))
            context.endPDFPage()
        }
        context.closePDF()
        return CGPDFDocument(CGDataProvider(data: data as CFData)!)!
    }

    func testComposeKeepsOnlyTheChosenPagesAndAddsHeaders() throws {
        var options = PrintOptions()
        options.headersAndFooters = true
        let data = try XCTUnwrap(PrintRenderer.compose(samplePDF(pages: 5), pages: [2, 4], options: options,
                                                       title: "Example Title", url: URL(string: "https://example.com/a"),
                                                       date: Date()))
        let doc = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(doc.pageCount, 2)
        let text = doc.page(at: 1)?.string ?? ""
        XCTAssertTrue(text.contains("Example Title"), text)
        XCTAssertTrue(text.contains("https://example.com/a"), text)
        XCTAssertTrue(text.contains("4/5"), "footer numbers pages as in the original: \(text)")
    }

    func testBlackAndWhiteDropsColor() throws {
        var options = PrintOptions()
        options.color = .blackAndWhite
        options.headersAndFooters = false
        let data = try XCTUnwrap(PrintRenderer.compose(samplePDF(pages: 1), pages: [1], options: options,
                                                       title: "", url: nil, date: Date()))
        let page = try XCTUnwrap(PDFDocument(data: data)?.page(at: 0))
        let image = page.thumbnail(of: NSSize(width: 306, height: 396), for: .mediaBox)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        // The red square sits around (200, 200) points from the bottom-left; sample its middle.
        let color = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide * 200 / 612, y: rep.pixelsHigh - rep.pixelsHigh * 200 / 792)?
            .usingColorSpace(.sRGB))
        XCTAssertEqual(color.redComponent, color.greenComponent, accuracy: 0.05, "\(color)")
        XCTAssertEqual(color.greenComponent, color.blueComponent, accuracy: 0.05, "\(color)")
    }

    // MARK: WebKit layout

    func testWebKitLaysALongPageOutIntoSeveralPages() async throws {
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        let window = NSWindow(contentRect: webView.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = webView
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        let paragraphs = (1...120).map { "<p>Paragraph \($0) of a long page.</p>" }.joined()
        let loaded = expectation(description: "loaded")
        let observer = LoadObserver { loaded.fulfill() }
        webView.navigationDelegate = observer
        webView.loadHTMLString("<html><body><h1>Print Test</h1>\(paragraphs)</body></html>", baseURL: nil)
        await fulfillment(of: [loaded], timeout: 10)

        let laidOut = await PrintRenderer.layOut(webView: webView, window: window, options: PrintOptions())
        let data = try XCTUnwrap(laidOut)
        let doc = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertGreaterThan(doc.pageCount, 1)
        XCTAssertTrue(doc.page(at: 0)?.string?.contains("Print Test") == true)
        _ = observer
    }
}

private final class LoadObserver: NSObject, WKNavigationDelegate {
    let done: () -> Void
    init(_ done: @escaping () -> Void) { self.done = done }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
}
