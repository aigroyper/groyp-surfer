import AppKit
import UniformTypeIdentifiers

/// Annotate for PDF tabs: open PDFKit over WebKit's viewer, save a marked-up copy, close.
extension TabStore {
    /// Opens Annotate on the selected PDF tab, or closes it when it's already open.
    func togglePDFMarkup() {
        guard let tab = selectedTab, tab.internalPage == nil, !tab.isStartPage else { return }
        if tab.pdfMarkup != nil { closePDFMarkup(tab); return }
        openPDFMarkup(tab)
    }

    func openPDFMarkup(_ tab: BrowserTab, done: ((PDFMarkupSession?) -> Void)? = nil) {
        guard tab.isShowingPDF || PDFMarkupSession.isDisplayingPDF(tab.webView) else {
            post(Notice(text: "Annotate works on PDFs", symbol: .highlighter, kind: .info))
            done?(nil)
            return
        }
        let source = tab.url ?? tab.displayURL
        let title = tab.displayTitle
        PDFMarkupSession.loadDocument(from: tab.webView) { [weak self, weak tab] document in
            guard let tab else { return }
            guard let document else {
                self?.post(Notice(text: "Couldn’t open this PDF for annotation", symbol: .highlighter, kind: .error))
                done?(nil)
                return
            }
            if document.isLocked {
                self?.post(Notice(text: "This PDF is locked, so it can’t be annotated", symbol: .highlighter, kind: .info))
                done?(nil)
                return
            }
            let session = PDFMarkupSession(document: document, source: source,
                                           suggestedName: PDFMarkupSession.annotatedName(for: source, title: title))
            tab.readerArticle = nil
            tab.pdfMarkup = session
            done?(session)
        }
    }

    /// Done: closes Annotate. Unsaved marks ask first.
    func closePDFMarkup(_ tab: BrowserTab) {
        guard let session = tab.pdfMarkup else { return }
        guard session.hasUnsavedChanges else { tab.pdfMarkup = nil; return }
        prompter.choose(title: "Save your annotations?",
                        message: "Your marks on this PDF aren’t saved yet. Closing without saving discards them.",
                        options: ["Save…", "Discard", "Keep Editing"]) { [weak self, weak tab] index in
            guard let self, let tab else { return }
            switch index {
            case 0: self.savePDFMarkup(session, tab: tab, closeAfter: true)
            case 1: tab.pdfMarkup = nil
            default: break
            }
        }
    }

    /// Save…: writes the PDF with its annotations wherever the person picks. A local PDF saved over
    /// itself reloads, so the page shows the new marks.
    func savePDFMarkup(_ session: PDFMarkupSession, tab: BrowserTab, closeAfter: Bool = false) {
        let panel = NSSavePanel()
        panel.title = "Save Annotated PDF"
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        if let source = session.source, source.isFileURL {
            panel.directoryURL = source.deletingLastPathComponent()
            panel.nameFieldStringValue = source.lastPathComponent
        } else {
            panel.nameFieldStringValue = session.suggestedName
        }
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self, weak tab] response in
            guard response == .OK, let url = panel.url, let self else { return }
            self.writePDFMarkup(session, to: url, tab: tab, closeAfter: closeAfter)
        }
        if let window = window ?? tab.webView.window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    func writePDFMarkup(_ session: PDFMarkupSession, to url: URL, tab: BrowserTab?, closeAfter: Bool = false) {
        do {
            guard try session.write(to: url) else {
                post(Notice(text: "Couldn’t save the annotated PDF", symbol: .fileText, kind: .error))
                return
            }
            post(Notice(text: "Saved \(url.lastPathComponent)", symbol: .fileText, kind: .success))
            guard let tab else { return }
            if closeAfter { tab.pdfMarkup = nil }
            if let source = session.source, source.isFileURL,
               source.standardizedFileURL.path == url.standardizedFileURL.path, tab.pdfMarkup == nil {
                tab.reload()
            }
        } catch {
            post(Notice(text: "Couldn’t save the annotated PDF", symbol: .fileText, kind: .error))
        }
    }
}
