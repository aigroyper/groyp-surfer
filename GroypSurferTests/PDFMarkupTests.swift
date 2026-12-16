import AppKit
import PDFKit
import XCTest
@testable import GroypSurfer

/// Annotate on PDF tabs: highlight, notes, drawing, erase, undo and save.
@MainActor
final class PDFMarkupTests: XCTestCase {
    /// A one-page PDF with real text, so PDFKit can find and select it.
    private func makeDocument() -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = CGDataConsumer(data: data as CFMutableData)!
        let context = CGContext(consumer: consumer, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        let text = NSAttributedString(string: "Groyp Surfer keeps your notes on this Mac.",
                                      attributes: [.font: NSFont(name: "Helvetica", size: 18)!])
        let line = CTLineCreateWithAttributedString(text)
        context.textPosition = CGPoint(x: 72, y: 700)
        CTLineDraw(line, context)
        context.endPDFPage()
        context.closePDF()
        return PDFDocument(data: data as Data)!
    }

    private func session() -> PDFMarkupSession {
        PDFMarkupSession(document: makeDocument(), source: URL(string: "https://example.com/files/report.pdf"), suggestedName: "report (annotated).pdf")
    }

    func testHighlightFoundText() {
        let s = session()
        XCTAssertTrue(s.mark(text: "notes", with: .highlight))
        let marks = s.document.page(at: 0)!.annotations
        XCTAssertEqual(marks.count, 1)
        XCTAssertEqual(marks.first?.type, "Highlight")
        XCTAssertTrue(s.hasUnsavedChanges)
        XCTAssertFalse(s.mark(text: "not in the document", with: .highlight))
    }

    func testUnderlineAndStrike() {
        let s = session()
        s.mark(text: "Groyp Surfer", with: .underline)
        s.mark(text: "Mac", with: .strikeOut)
        XCTAssertEqual(s.document.page(at: 0)!.annotations.compactMap(\.type).sorted(), ["StrikeOut", "Underline"])
    }

    func testNoteDrawEraseUndoRedo() {
        let s = session()
        let page = s.document.page(at: 0)!
        let note = s.addNote("Check this", at: CGPoint(x: 100, y: 600), on: page)
        XCTAssertEqual(note?.type, "FreeText")
        XCTAssertEqual(note?.contents, "Check this")
        XCTAssertNil(s.addNote("   ", at: .zero, on: page))
        let ink = s.addStroke([CGPoint(x: 100, y: 100), CGPoint(x: 150, y: 140), CGPoint(x: 200, y: 100)], on: page)
        XCTAssertEqual(ink?.type, "Ink")
        XCTAssertNil(s.addStroke([CGPoint(x: 1, y: 1)], on: page))
        XCTAssertEqual(page.annotations.count, 2)

        XCTAssertTrue(s.erase(at: CGPoint(x: 150, y: 120), on: page))
        XCTAssertEqual(page.annotations.count, 1)
        XCTAssertFalse(s.erase(at: CGPoint(x: 500, y: 300), on: page))

        s.undo() // erase undone
        XCTAssertEqual(page.annotations.count, 2)
        s.undo(); s.undo()
        XCTAssertTrue(page.annotations.isEmpty)
        XCTAssertFalse(s.hasUnsavedChanges, "back where it started")
        s.redo()
        XCTAssertEqual(page.annotations.first?.contents, "Check this")
    }

    func testEditNoteAndEmptyRemoves() {
        let s = session()
        let page = s.document.page(at: 0)!
        let note = s.addNote("First", at: CGPoint(x: 100, y: 600), on: page)!
        s.editNote(note, text: "Second, a little longer")
        XCTAssertEqual(note.contents, "Second, a little longer")
        s.undo()
        XCTAssertEqual(note.contents, "First")
        s.editNote(note, text: "")
        XCTAssertTrue(page.annotations.isEmpty)
    }

    func testLinksAreNotErased() {
        let s = session()
        let page = s.document.page(at: 0)!
        let link = PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 50, height: 20), forType: .link, withProperties: nil)
        page.addAnnotation(link)
        XCTAssertFalse(s.erase(at: CGPoint(x: 20, y: 20), on: page))
        XCTAssertEqual(page.annotations.count, 1)
    }

    func testNoteStaysOnPage() {
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let box = PDFMarkupSession.noteBounds(for: "A note", at: CGPoint(x: 605, y: 5), in: page)
        XCTAssertTrue(page.contains(box))
        XCTAssertLessThanOrEqual(box.width, 220)
    }

    func testSaveKeepsAnnotationsAndClearsUnsaved() throws {
        let s = session()
        let page = s.document.page(at: 0)!
        s.mark(text: "notes", with: .highlight)
        s.addNote("Saved note", at: CGPoint(x: 100, y: 500), on: page)
        s.addStroke([CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 200)], on: page)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("markup-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(try s.write(to: url))
        XCTAssertFalse(s.hasUnsavedChanges)
        let reopened = try XCTUnwrap(PDFDocument(url: url))
        let types = reopened.page(at: 0)!.annotations.compactMap(\.type).sorted()
        XCTAssertEqual(types, ["FreeText", "Highlight", "Ink"])
        XCTAssertEqual(reopened.page(at: 0)!.annotations.first { $0.type == "FreeText" }?.contents, "Saved note")
        s.undo()
        XCTAssertTrue(s.hasUnsavedChanges)
    }

    func testAnnotatedName() {
        XCTAssertEqual(PDFMarkupSession.annotatedName(for: URL(string: "https://e.com/a/My%20Report.pdf"), title: "x"), "My Report (annotated).pdf")
        XCTAssertEqual(PDFMarkupSession.annotatedName(for: URL(string: "https://e.com/"), title: "Quarterly: Q3"), "Quarterly- Q3 (annotated).pdf")
    }
}
