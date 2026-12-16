import AppKit
import PDFKit
import WebKit

/// Marking up a PDF the tab shows: highlight, underline and strike through text, add notes, draw,
/// erase, undo, and save a copy. WebKit's own PDF viewer can't edit, so Annotate opens the same
/// file in PDFKit over the page (`PDFMarkupOverlay`). Everything stays on this Mac: the bytes are
/// the ones WebKit already loaded, and saving goes through the save panel.
@MainActor
final class PDFMarkupSession: ObservableObject {
    enum Tool: String, CaseIterable, Identifiable {
        case select, highlight, underline, strikeOut, note, draw, erase
        var id: String { rawValue }

        var title: String {
            switch self {
            case .select: "Select"
            case .highlight: "Highlight"
            case .underline: "Underline"
            case .strikeOut: "Strike through"
            case .note: "Note"
            case .draw: "Draw"
            case .erase: "Erase"
            }
        }

        /// Text tools mark whatever text is selected when the mouse comes up.
        var marksText: Bool { self == .highlight || self == .underline || self == .strikeOut }

        var subtype: PDFAnnotationSubtype? {
            switch self {
            case .highlight: .highlight
            case .underline: .underline
            case .strikeOut: .strikeOut
            default: nil
            }
        }
    }

    /// The pen and marker colors, as in Preview.
    static let palette: [(name: String, color: NSColor)] = [
        ("Yellow", NSColor(srgbRed: 1.0, green: 0.86, blue: 0.2, alpha: 1)),
        ("Green", NSColor(srgbRed: 0.35, green: 0.85, blue: 0.4, alpha: 1)),
        ("Blue", NSColor(srgbRed: 0.3, green: 0.6, blue: 1.0, alpha: 1)),
        ("Pink", NSColor(srgbRed: 1.0, green: 0.45, blue: 0.7, alpha: 1)),
        ("Red", NSColor(srgbRed: 0.92, green: 0.2, blue: 0.2, alpha: 1)),
        ("Black", NSColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1)),
    ]

    /// One change, so Undo and Redo can put it back.
    enum Change {
        case added(PDFAnnotation, PDFPage)
        case removed(PDFAnnotation, PDFPage)
        case edited(PDFAnnotation, from: String, to: String)
    }

    let document: PDFDocument
    /// The page the PDF came from. A `file:` address can be saved back in place.
    let source: URL?
    let suggestedName: String
    @Published var tool: Tool = .highlight
    @Published var colorIndex = 0
    /// Pen width for Draw, in PDF points.
    @Published var lineWidth: CGFloat = 3
    @Published private(set) var undoStack: [Change] = []
    @Published private(set) var redoStack: [Change] = []
    /// `undoStack.count` at the last save. Unsaved while they differ.
    @Published private(set) var savedDepth = 0
    /// Set by the view: the selection to mark when a text tool is chosen with text already selected.
    weak var view: PDFView?

    init(document: PDFDocument, source: URL?, suggestedName: String) {
        self.document = document
        self.source = source
        self.suggestedName = suggestedName
    }

    var color: NSColor { Self.palette[min(max(colorIndex, 0), Self.palette.count - 1)].color }
    var hasUnsavedChanges: Bool { undoStack.count != savedDepth }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Annotations this session may erase: markup, ink and notes. Links and form fields stay.
    static func isErasable(_ annotation: PDFAnnotation) -> Bool {
        let erasable: Set<String> = ["Highlight", "Underline", "StrikeOut", "Ink", "FreeText", "Text", "Square", "Circle", "Line"]
        return erasable.contains(annotation.type ?? "")
    }

    // MARK: Text markup

    /// Marks each line of `selection` with the current text tool. Returns how many lines were marked.
    @discardableResult
    func mark(_ selection: PDFSelection, with tool: Tool? = nil) -> Int {
        guard let subtype = (tool ?? self.tool).subtype else { return 0 }
        var count = 0
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let bounds = line.bounds(for: page)
                guard bounds.width > 0.5, bounds.height > 0.5 else { continue }
                let annotation = PDFAnnotation(bounds: bounds, forType: subtype, withProperties: nil)
                annotation.color = subtype == .highlight ? color.withAlphaComponent(0.45) : color
                annotation.userName = "Groyp Surfer"
                annotation.modificationDate = Date()
                add(annotation, to: page)
                count += 1
            }
        }
        return count
    }

    /// Finds `text` in the document and marks its first match. For scripted checks and the assistant.
    @discardableResult
    func mark(text: String, with tool: Tool) -> Bool {
        guard let match = document.findString(text, withOptions: [.caseInsensitive]).first else { return false }
        return mark(match, with: tool) > 0
    }

    // MARK: Notes

    /// A visible text box at `point` (page space), sized to its text.
    @discardableResult
    func addNote(_ text: String, at point: CGPoint, on page: PDFPage) -> PDFAnnotation? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let bounds = Self.noteBounds(for: text, at: point, in: page.bounds(for: .mediaBox))
        let note = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
        note.contents = text
        note.font = NSFont(name: "Helvetica", size: 12) ?? .systemFont(ofSize: 12)
        note.fontColor = .black
        note.color = color.withAlphaComponent(0.35)
        note.alignment = .left
        let border = PDFBorder()
        border.lineWidth = 1
        note.border = border
        note.userName = "Groyp Surfer"
        note.modificationDate = Date()
        add(note, to: page)
        return note
    }

    func editNote(_ note: PDFAnnotation, text: String) {
        let old = note.contents ?? ""
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != old else { return }
        guard !text.isEmpty, let page = note.page else {
            if let page = note.page { remove(note, from: page) }
            return
        }
        apply(text, to: note, on: page)
        record(.edited(note, from: old, to: text))
    }

    private func apply(_ text: String, to note: PDFAnnotation, on page: PDFPage) {
        note.contents = text
        let origin = CGPoint(x: note.bounds.minX, y: note.bounds.maxY)
        note.bounds = Self.noteBounds(for: text, at: origin, in: page.bounds(for: .mediaBox))
        note.modificationDate = Date()
    }

    /// Up to 220 points wide, as tall as the wrapped text, top-left at `point`, kept on the page.
    nonisolated static func noteBounds(for text: String, at point: CGPoint, in page: CGRect) -> CGRect {
        let font = NSFont(name: "Helvetica", size: 12) ?? .systemFont(ofSize: 12)
        let size = (text as NSString).boundingRect(with: CGSize(width: 212, height: 10_000),
                                                   options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                   attributes: [.font: font]).size
        let width = min(220, max(60, ceil(size.width) + 10))
        let height = ceil(size.height) + 8
        var x = point.x, y = point.y - height
        x = min(max(page.minX, x), max(page.minX, page.maxX - width))
        y = min(max(page.minY, y), max(page.minY, page.maxY - height))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    // MARK: Drawing

    /// An ink stroke through `points` (page space). Fewer than two points draws nothing.
    @discardableResult
    func addStroke(_ points: [CGPoint], on page: PDFPage) -> PDFAnnotation? {
        guard let ink = Self.inkAnnotation(points, on: page, color: color, width: lineWidth) else { return nil }
        add(ink, to: page)
        return ink
    }

    /// The ink annotation for a stroke, not yet on the page. The view also uses it for the live preview.
    static func inkAnnotation(_ points: [CGPoint], on page: PDFPage, color: NSColor, width: CGFloat) -> PDFAnnotation? {
        guard points.count >= 2 else { return nil }
        let xs = points.map(\.x), ys = points.map(\.y)
        let pad = width + 2
        let bounds = CGRect(x: xs.min()! - pad, y: ys.min()! - pad,
                            width: xs.max()! - xs.min()! + pad * 2, height: ys.max()! - ys.min()! + pad * 2)
        let ink = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        // Ink paths are relative to the annotation's origin.
        path.move(to: CGPoint(x: points[0].x - bounds.minX, y: points[0].y - bounds.minY))
        for point in points.dropFirst() { path.line(to: CGPoint(x: point.x - bounds.minX, y: point.y - bounds.minY)) }
        ink.add(path)
        let border = PDFBorder()
        border.lineWidth = width
        ink.border = border
        ink.color = color
        ink.userName = "Groyp Surfer"
        ink.modificationDate = Date()
        return ink
    }

    // MARK: Erase

    /// Removes the top erasable annotation under `point` (page space). Returns whether one went.
    @discardableResult
    func erase(at point: CGPoint, on page: PDFPage) -> Bool {
        guard let hit = page.annotations.reversed().first(where: { Self.isErasable($0) && $0.bounds.insetBy(dx: -3, dy: -3).contains(point) })
        else { return false }
        remove(hit, from: page)
        return true
    }

    // MARK: Undo

    func undo() {
        guard let change = undoStack.popLast() else { return }
        revert(change)
        redoStack.append(change)
    }

    func redo() {
        guard let change = redoStack.popLast() else { return }
        switch change {
        case .added(let a, let page): page.addAnnotation(a)
        case .removed(let a, let page): page.removeAnnotation(a)
        case .edited(let a, _, let to): if let page = a.page { apply(to, to: a, on: page) }
        }
        undoStack.append(change)
    }

    private func revert(_ change: Change) {
        switch change {
        case .added(let a, let page): page.removeAnnotation(a)
        case .removed(let a, let page): page.addAnnotation(a)
        case .edited(let a, let from, _): if let page = a.page { apply(from, to: a, on: page) }
        }
    }

    private func add(_ annotation: PDFAnnotation, to page: PDFPage) {
        page.addAnnotation(annotation)
        record(.added(annotation, page))
    }

    private func remove(_ annotation: PDFAnnotation, from page: PDFPage) {
        page.removeAnnotation(annotation)
        record(.removed(annotation, page))
    }

    private func record(_ change: Change) {
        // An undone change past the saved point can't come back, so the saved state is gone too.
        if savedDepth > undoStack.count { savedDepth = -1 }
        undoStack.append(change)
        redoStack.removeAll()
    }

    // MARK: Saving

    /// The PDF with every annotation, ready to write.
    func data() -> Data? { document.dataRepresentation() }

    @discardableResult
    func write(to url: URL) throws -> Bool {
        guard let data = data() else { return false }
        try data.write(to: url, options: .atomic)
        savedDepth = undoStack.count
        return true
    }

    // MARK: Loading

    /// The bytes of the PDF `webView` shows: WebKit's copy of the main resource (no second download),
    /// else the file itself for a `file:` page.
    static func loadDocument(from webView: WKWebView, done: @escaping (PDFDocument?) -> Void) {
        let fallback = { @MainActor in
            if let url = webView.url, url.isFileURL, let doc = PDFDocument(url: url) { done(doc) } else { done(nil) }
        }
        let selector = NSSelectorFromString("_getMainResourceDataWithCompletionHandler:")
        guard let method = class_getInstanceMethod(object_getClass(webView), selector) else { fallback(); return }
        typealias Getter = @convention(c) (AnyObject, Selector, @convention(block) (NSData?, NSError?) -> Void) -> Void
        let handler: @convention(block) (NSData?, NSError?) -> Void = { data, _ in
            Task { @MainActor in
                if let data, let doc = PDFDocument(data: data as Data) { done(doc) } else { fallback() }
            }
        }
        unsafeBitCast(method_getImplementation(method), to: Getter.self)(webView, selector, handler)
    }

    /// Whether `webView` is showing a PDF in WebKit's own viewer.
    static func isDisplayingPDF(_ webView: WKWebView) -> Bool {
        let getter = NSSelectorFromString("_isDisplayingPDF")
        if let method = class_getInstanceMethod(object_getClass(webView), getter) {
            typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
            return unsafeBitCast(method_getImplementation(method), to: Getter.self)(webView, getter)
        }
        return webView.url?.pathExtension.lowercased() == "pdf"
    }

    /// "report.pdf" → "report (annotated).pdf". The page title is used when the address has no file name.
    nonisolated static func annotatedName(for url: URL?, title: String) -> String {
        var base = url?.deletingPathExtension().lastPathComponent.removingPercentEncoding ?? ""
        if base.isEmpty || base == "/" { base = title }
        base = base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = "Document" }
        return String(base.prefix(80)) + " (annotated).pdf"
    }
}
