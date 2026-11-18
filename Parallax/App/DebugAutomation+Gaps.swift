#if DEBUG
import AppKit
import PDFKit

/// DEBUG automation for per-site JavaScript, Annotate, browser import and screen sharing.
extension DebugAutomation {
    static func runGaps(_ cmd: String, _ arg: String, store: TabStore) async {
        let parts = arg.components(separatedBy: ",")
        switch cmd {
        case "sitejs":
            store.siteSettings.setJavaScript(parts.count > 1 ? parts[1] != "off" : true, host: parts[0])
            log("  javascript(\(parts[0]))=\(store.siteSettings.policy(for: parts[0]).allowsJavaScript)")
        case "pdfmarkup":
            store.togglePDFMarkup()
            try? await Task.sleep(for: .seconds(1))
            log("  pdf=\(store.selectedTab?.isShowingPDF ?? false) markup=\(store.selectedTab?.pdfMarkup != nil)")
        case "pdftool":
            store.selectedTab?.pdfMarkup?.tool = PDFMarkupSession.Tool(rawValue: arg) ?? .select
        case "pdfmark":
            let tool = PDFMarkupSession.Tool(rawValue: parts[0]) ?? .highlight
            log("  marked=\(store.selectedTab?.pdfMarkup?.mark(text: parts.dropFirst().joined(separator: ","), with: tool) ?? false)")
        case "pdfnote":
            guard let session = store.selectedTab?.pdfMarkup, let page = session.document.page(at: 0), parts.count > 2 else { return }
            session.addNote(parts.dropFirst(2).joined(separator: ","), at: CGPoint(x: Double(parts[0]) ?? 72, y: Double(parts[1]) ?? 600), on: page)
        case "pdfundo":
            store.selectedTab?.pdfMarkup?.undo()
        case "pdfsave":
            guard let session = store.selectedTab?.pdfMarkup else { return }
            store.writePDFMarkup(session, to: URL(fileURLWithPath: arg), tab: store.selectedTab)
        case "pdfdone":
            if let tab = store.selectedTab { store.closePDFMarkup(tab) }
        case "pdfstate":
            guard let session = store.selectedTab?.pdfMarkup else { log("  markup=nil"); return }
            let types = (0..<session.document.pageCount).flatMap { session.document.page(at: $0)?.annotations.compactMap(\.type) ?? [] }
            log("  tool=\(session.tool.rawValue) annotations=\(types) unsaved=\(session.hasUnsavedChanges) undo=\(session.undoStack.count)")
        case "importbrowser":
            store.importBrowserFolder(URL(fileURLWithPath: parts[0]), pick: parts.count > 1 ? Int(parts[1]) : nil)
            try? await Task.sleep(for: .milliseconds(300))
            log("  notice=\(store.notice?.text.debugDescription ?? "nil")")
            log("  history=\(store.history?.entries.count ?? -1) bookmarks=\(store.bookmarks?.bookmarks.count ?? -1)")
        case "historycount":
            log("  history=\(store.history?.entries.count ?? -1) bookmarks=\(store.bookmarks?.bookmarks.count ?? -1)")
        case "sheetbutton", "sheettext":
            func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
            guard let sheet = NSApp.windows.compactMap(\.attachedSheet).first, let content = sheet.contentView else {
                log("  no sheet"); return
            }
            let views = all(content)
            if cmd == "sheettext" {
                let field = views.compactMap { $0 as? NSTextField }.first { $0.isEditable }
                field?.stringValue = arg
                log("  typed=\(field != nil)")
            } else {
                let button = views.compactMap { $0 as? NSButton }.first { $0.title == arg }
                log("  pressed=\(button?.title ?? "nil") of \(views.compactMap { ($0 as? NSButton)?.title }.filter { !$0.isEmpty })")
                button?.performClick(nil)
            }
        case "sharestate":
            guard let tab = store.selectedTab else { return }
            log("  sharing=\(tab.isSharingScreen) state=\(ScreenSharing.state(of: tab.webView).map(String.init) ?? "nil")")
        case "pdfwhere":
            // Window point (top-left origin) of the start and end of `arg` in the Annotate view.
            guard let session = store.selectedTab?.pdfMarkup, let view = session.view, let window = view.window,
                  let match = session.document.findString(arg, withOptions: [.caseInsensitive]).first,
                  let page = match.pages.first else { log("  not found"); return }
            let b = view.convert(match.bounds(for: page), from: page)
            let w = view.convert(b, to: nil)
            let h = window.contentView?.bounds.height ?? 0
            log("  where=\(Int(w.minX + 2)),\(Int(h - w.midY)),\(Int(w.maxX - 2)),\(Int(h - w.midY))")
        case "hit":
            guard let window = store.window, let frameView = window.contentView?.superview, parts.count == 2,
                  let x = Double(parts[0]), let y = Double(parts[1]) else { return }
            let hit = frameView.hitTest(CGPoint(x: x, y: frameView.bounds.height - y))
            var chain: [String] = []
            var v = hit
            while let view = v, chain.count < 6 { chain.append(String(describing: type(of: view))); v = view.superview }
            log("  hit=\(chain)")
        default:
            break
        }
    }
}
#endif
