import AppKit
import PDFKit
import WebKit

// MARK: - Options

/// Choices in the print preview. Everything that changes the pages is here; the
/// destination and copies are not, since they don't change what is drawn.
struct PrintOptions: Equatable {
    enum Layout: String, CaseIterable, Identifiable, Hashable {
        case portrait, landscape
        var id: String { rawValue }
        var label: String { self == .portrait ? "Portrait" : "Landscape" }
    }

    enum Paper: String, CaseIterable, Identifiable, Hashable {
        case letter, legal, a4, a3, tabloid
        var id: String { rawValue }
        var label: String {
            switch self {
            case .letter: "Letter"
            case .legal: "Legal"
            case .a4: "A4"
            case .a3: "A3"
            case .tabloid: "Tabloid"
            }
        }
        /// Portrait size in points.
        var size: NSSize {
            switch self {
            case .letter: NSSize(width: 612, height: 792)
            case .legal: NSSize(width: 612, height: 1008)
            case .a4: NSSize(width: 595.28, height: 841.89)
            case .a3: NSSize(width: 841.89, height: 1190.55)
            case .tabloid: NSSize(width: 792, height: 1224)
            }
        }
        /// Letter in the US and Canada, A4 elsewhere, as Chrome picks.
        static var regionDefault: Paper {
            let region = Locale.current.region?.identifier ?? "US"
            return ["US", "CA", "MX", "PH", "CL", "CO", "VE"].contains(region) ? .letter : .a4
        }
    }

    enum Margins: String, CaseIterable, Identifiable, Hashable {
        case standard, minimum, none
        var id: String { rawValue }
        var label: String {
            switch self {
            case .standard: "Default"
            case .minimum: "Minimum"
            case .none: "None"
            }
        }
        var points: CGFloat {
            switch self {
            case .standard: 28.8 // 0.4 in, as Chrome
            case .minimum: 14.4
            case .none: 0
            }
        }
    }

    enum Color: String, CaseIterable, Identifiable, Hashable {
        case color, blackAndWhite
        var id: String { rawValue }
        var label: String { self == .color ? "Color" : "Black and white" }
    }

    var layout: Layout = .portrait
    var paper: Paper = .regionDefault
    var margins: Margins = .standard
    var color: Color = .color
    /// Percent. 100 fits the page width as the browser lays it out.
    var scale: Int = 100
    var headersAndFooters = true
    var backgroundGraphics = false
    /// Text from the Pages field. Empty means every page.
    var pageRange = ""

    static let scaleRange = 10...200

    /// Page size in points with the layout applied.
    var pageSize: NSSize {
        let s = paper.size
        return layout == .portrait ? s : NSSize(width: s.height, height: s.width)
    }

    /// Settings for laying out the web page. The output always goes to a file; the preview
    /// is that file, and printing sends the same file to the printer.
    func layoutPrintInfo(savingTo url: URL) -> NSPrintInfo {
        let info = NSPrintInfo(dictionary: [
            .jobDisposition: NSPrintInfo.JobDisposition.save,
            .jobSavingURL: url,
        ])
        // Setting the orientation after the size swaps the size to match, so the order matters.
        info.paperSize = paper.size
        info.orientation = layout == .portrait ? .portrait : .landscape
        info.topMargin = margins.points
        info.bottomMargin = margins.points
        info.leftMargin = margins.points
        info.rightMargin = margins.points
        info.scalingFactor = CGFloat(Self.clampScale(scale)) / 100
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        return info
    }

    static func clampScale(_ value: Int) -> Int {
        min(scaleRange.upperBound, max(scaleRange.lowerBound, value))
    }
}

// MARK: - Page ranges

enum PageRange {
    /// Parses Chrome-style page lists such as `1-5, 8, 11-13` into 1-based page numbers.
    /// Empty text means every page. Returns nil when the text is invalid or names a page past `count`.
    static func parse(_ text: String, pageCount count: Int) -> [Int]? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return Array(1...max(count, 1)).filter { $0 <= count } }
        var pages = Set<Int>()
        for part in trimmed.split(separator: ",", omittingEmptySubsequences: true) {
            let piece = part.trimmingCharacters(in: .whitespaces)
            guard !piece.isEmpty else { continue }
            let bounds = piece.split(separator: "-", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            switch bounds.count {
            case 1:
                guard let n = Int(bounds[0]), (1...count).contains(n) else { return nil }
                pages.insert(n)
            case 2:
                guard let a = Int(bounds[0]), (1...count).contains(a) else { return nil }
                // "3-" runs to the last page, as in Chrome.
                let b = bounds[1].isEmpty ? count : Int(bounds[1])
                guard let b, (a...count).contains(b) else { return nil }
                pages.formUnion(a...b)
            default:
                return nil
            }
        }
        return pages.isEmpty ? nil : pages.sorted()
    }
}

// MARK: - Job

/// One print preview: lays the page out with the chosen options, shows the result, and sends
/// that same PDF to a printer or to a file.
@MainActor
final class PrintJob: ObservableObject {
    enum Destination: Hashable {
        case pdf
        case printer(String)

        var label: String {
            switch self {
            case .pdf: "Save as PDF"
            case .printer(let name): name
            }
        }
    }

    @Published var options = PrintOptions() { didSet { if options != oldValue { scheduleRender() } } }
    @Published var destination: Destination
    @Published var copies = 1
    @Published private(set) var preview: PDFDocument?
    /// The preview's pages drawn as images, for the page list on the left.
    @Published private(set) var pageImages: [NSImage] = []
    @Published private(set) var isRendering = false
    @Published private(set) var failed = false
    /// Pages the web page lays out to, before the range is applied.
    @Published private(set) var sourcePageCount = 0

    let title: String
    let pageURL: URL?
    let printers: [String]
    private weak var webView: WKWebView?
    private var renderTask: Task<Void, Never>?
    private var generation = 0
    private var baseData: Data?
    private var baseOptions: PrintOptions?

    init(webView: WKWebView, title: String, pageURL: URL?) {
        self.webView = webView
        self.title = title
        self.pageURL = pageURL
        printers = NSPrinter.printerNames
        if let current = NSPrintInfo.shared.printer.name as String?, printers.contains(current) {
            destination = .printer(current)
        } else {
            destination = printers.first.map(Destination.printer) ?? .pdf
        }
        scheduleRender(after: 0)
    }

    var destinations: [Destination] { [.pdf] + printers.map(Destination.printer) }

    /// Pages that will be printed, or nil if the Pages field is invalid.
    var selectedPages: [Int]? {
        guard sourcePageCount > 0 else { return nil }
        return PageRange.parse(options.pageRange, pageCount: sourcePageCount)
    }

    var printedPageCount: Int { (selectedPages?.count ?? 0) * (destination == .pdf ? 1 : max(1, copies)) }

    // MARK: Rendering

    private func scheduleRender(after delay: TimeInterval = 0.25) {
        renderTask?.cancel()
        generation += 1
        let mine = generation
        renderTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            await self?.render(generation: mine)
        }
    }

    private func render(generation mine: Int) async {
        guard let webView, let window = webView.window else { failed = true; return }
        isRendering = true
        failed = false
        let options = self.options
        // Only re-run WebKit's layout when something that moves content changed.
        var layoutChanged = baseData == nil
        if let base = baseOptions {
            layoutChanged = layoutChanged || base.paper != options.paper || base.layout != options.layout
                || base.margins != options.margins || base.scale != options.scale
                || base.backgroundGraphics != options.backgroundGraphics
        }
        if layoutChanged {
            let data = await PrintRenderer.layOut(webView: webView, window: window, options: options)
            guard mine == generation else { return }
            baseData = data
            baseOptions = options
        }
        guard let base = baseData, let doc = CGPDFDocument(CGDataProvider(data: base as CFData)!) else {
            isRendering = false
            failed = true
            return
        }
        sourcePageCount = doc.numberOfPages
        let pages = PageRange.parse(options.pageRange, pageCount: doc.numberOfPages) ?? Array(1...max(1, doc.numberOfPages))
        let final = PrintRenderer.compose(doc, pages: pages, options: options, title: title, url: pageURL, date: Date())
        guard mine == generation else { return }
        preview = final.flatMap(PDFDocument.init(data:))
        pageImages = preview.map(PrintRenderer.images) ?? []
        failed = preview == nil
        isRendering = false
    }

    // MARK: Output

    /// Sends the previewed pages to the chosen destination. `systemDialog` shows the macOS print panel first.
    func run(in window: NSWindow, systemDialog: Bool = false, finished: @escaping (Bool) -> Void) {
        guard let preview else { finished(false); return }
        switch destination {
        case .pdf where !systemDialog:
            savePDF(preview, in: window, finished: finished)
        default:
            let info = NSPrintInfo()
            if case .printer(let name) = destination, let printer = NSPrinter(name: name) { info.printer = printer }
            info.paperSize = options.paper.size
            info.orientation = options.layout == .portrait ? .portrait : .landscape
            info.topMargin = 0; info.bottomMargin = 0; info.leftMargin = 0; info.rightMargin = 0
            info.dictionary()[NSPrintInfo.AttributeKey.copies] = max(1, copies)
            guard let operation = preview.printOperation(for: info, scalingMode: .pageScaleNone, autoRotate: false) else {
                finished(false); return
            }
            operation.jobTitle = title
            operation.showsPrintPanel = systemDialog
            operation.showsProgressPanel = true
            PrintRenderer.runModal(operation, for: window) { ok in finished(ok) }
        }
    }

    private func savePDF(_ document: PDFDocument, in window: NSWindow, finished: @escaping (Bool) -> Void) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = PrintRenderer.fileName(for: title)
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { finished(false); return }
            finished(document.write(to: url))
        }
    }
}

// MARK: - Rendering helpers

enum PrintRenderer {
    /// Lays the web page out into pages with WebKit's print path and returns the PDF.
    @MainActor
    static func layOut(webView: WKWebView, window: NSWindow, options: PrintOptions) async -> Data? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("parallax-print-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let preferences = webView.configuration.preferences
        let hadBackgrounds = preferences.shouldPrintBackgrounds
        preferences.shouldPrintBackgrounds = options.backgroundGraphics
        defer { preferences.shouldPrintBackgrounds = hadBackgrounds }

        let operation = webView.printOperation(with: options.layoutPrintInfo(savingTo: url))
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        // WebKit's print view starts at zero size and prints blank pages unless it is given one.
        operation.view?.frame = webView.bounds
        let ok = await withCheckedContinuation { continuation in
            runModal(operation, for: window) { continuation.resume(returning: $0) }
        }
        return ok ? try? Data(contentsOf: url) : nil
    }

    /// Draws the chosen pages, with headers and footers and black-and-white applied, into a new PDF.
    static func compose(_ source: CGPDFDocument, pages: [Int], options: PrintOptions,
                        title: String, url: URL?, date: Date) -> Data? {
        let out = NSMutableData()
        guard let consumer = CGDataConsumer(data: out as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { return nil }
        let total = source.numberOfPages
        for number in pages {
            guard let page = source.page(at: number) else { continue }
            var box = page.getBoxRect(.mediaBox)
            let boxData = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
            context.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
            let grayscale = options.color == .blackAndWhite
            if grayscale { context.beginTransparencyLayer(auxiliaryInfo: nil) }
            context.drawPDFPage(page)
            if options.headersAndFooters && options.margins != .none {
                drawHeaderAndFooter(in: context, box: box, margin: options.margins.points,
                                    title: title, url: url, date: date, page: number, of: total)
            }
            if grayscale {
                // Keeps each pixel's brightness and drops its color.
                context.setBlendMode(.saturation)
                context.setFillColor(CGColor(gray: 0.5, alpha: 1))
                context.fill(box)
                context.endTransparencyLayer()
            }
            context.endPDFPage()
        }
        context.closePDF()
        return out.length > 0 ? out as Data : nil
    }

    private static func drawHeaderAndFooter(in context: CGContext, box: CGRect, margin: CGFloat,
                                            title: String, url: URL?, date: Date, page: Int, of total: Int) {
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.current = previous }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 8),
            .foregroundColor: NSColor.black,
        ]
        let inset: CGFloat = max(margin * 0.5, 6)
        let lineHeight: CGFloat = 10
        let width = box.width - inset * 2
        func draw(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, align: NSTextAlignment) {
            let style = NSMutableParagraphStyle()
            style.alignment = align
            style.lineBreakMode = .byTruncatingMiddle
            var attrs = attributes
            attrs[.paragraphStyle] = style
            (text as NSString).draw(in: CGRect(x: x, y: y, width: width, height: lineHeight), withAttributes: attrs)
        }
        let topY = box.maxY - inset - lineHeight * 0.5
        let bottomY = box.minY + inset - lineHeight * 0.5
        draw(date.formatted(date: .numeric, time: .shortened), x: box.minX + inset, y: topY, width: width * 0.3, align: .left)
        draw(title, x: box.minX + inset + width * 0.3, y: topY, width: width * 0.7, align: .center)
        draw(url?.absoluteString ?? "", x: box.minX + inset, y: bottomY, width: width * 0.8, align: .left)
        draw("\(page)/\(total)", x: box.minX + inset + width * 0.8, y: bottomY, width: width * 0.2, align: .right)
    }

    /// Draws each page at about 2× a 560-point-wide preview.
    static func images(of document: PDFDocument) -> [NSImage] {
        (0..<document.pageCount).compactMap { index in
            guard let page = document.page(at: index) else { return nil }
            let box = page.bounds(for: .mediaBox)
            let scale = 1120 / max(box.width, 1)
            return page.thumbnail(of: NSSize(width: box.width * scale, height: box.height * scale), for: .mediaBox)
        }
    }

    static func fileName(for title: String) -> String {
        let raw = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = (raw.isEmpty ? "Page" : raw).replacingOccurrences(of: "/", with: "-")
        return String(safe.prefix(80)) + ".pdf"
    }

    /// `NSPrintOperation.runModal` with a closure in place of the selector callback.
    @MainActor
    static func runModal(_ operation: NSPrintOperation, for window: NSWindow, done: @escaping (Bool) -> Void) {
        let delegate = PrintCallback(done)
        PrintCallback.live.insert(delegate)
        operation.runModal(for: window, delegate: delegate,
                           didRun: #selector(PrintCallback.printOperationDidRun(_:success:contextInfo:)),
                           contextInfo: nil)
    }
}

private final class PrintCallback: NSObject, @unchecked Sendable {
    @MainActor static var live = Set<PrintCallback>()
    let done: (Bool) -> Void
    init(_ done: @escaping (Bool) -> Void) { self.done = done }

    /// AppKit calls this on its own print thread when no panels are shown.
    @objc func printOperationDidRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                Self.live.remove(self)
                self.done(success)
            }
        }
    }
}
