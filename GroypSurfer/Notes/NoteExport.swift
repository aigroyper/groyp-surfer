import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// The choices in the Export dialog, as Notion offers them (no database views, subpages or CSV).
struct NoteExportOptions: Equatable {
    enum Format: String, CaseIterable, Identifiable, Hashable {
        case pdf, html, markdown
        var id: String { rawValue }
        var label: String {
            switch self {
            case .pdf: "PDF"
            case .html: "HTML"
            case .markdown: "Markdown"
            }
        }
    }

    enum Content: String, CaseIterable, Identifiable, Hashable {
        case everything, noFiles
        var id: String { rawValue }
        var label: String { self == .everything ? "Everything" : "Exclude files and images" }
    }

    var format: Format = .pdf
    var content: Content = .everything
    var paper: PrintOptions.Paper = .regionDefault
    /// Percent, for PDF.
    var scale: Int = 100

    var excludesImages: Bool { content == .noFiles }
}

/// Writes a note out as PDF, HTML or Markdown.
@MainActor
enum NoteExporter {
    /// Asks where to save, then writes the export. `done` gets a message for the notice bar.
    static func export(from editor: NoteEditorController, options: NoteExportOptions, window: NSWindow?,
                       done: @escaping (Result<URL, Error>) -> Void) {
        guard let doc = editor.document else { return }
        editor.flush()
        let title = doc.url.deletingPathExtension().lastPathComponent
        Task { @MainActor in
            // Give the page's pending save a moment to land, then read what's on disk.
            try? await Task.sleep(for: .milliseconds(150))
            let markdown = NotesLibrary.shared.read(doc.url) ?? doc.text
            let bodyHTML = await editor.evaluate("notes.exportHTML(\(options.excludesImages))") as? String ?? ""
            let images = markdown.range(of: #"!\[[^\]]*\]\((?!https?:|data:)[^)]+\)"#, options: .regularExpression) != nil
            let zipMarkdown = options.format == .markdown && !options.excludesImages && images

            let panel = NSSavePanel()
            panel.canCreateDirectories = true
            panel.title = "Export \(options.format.label)"
            let safe = PrintRenderer.fileName(for: title).replacingOccurrences(of: ".pdf", with: "")
            switch options.format {
            case .pdf: panel.allowedContentTypes = [.pdf]; panel.nameFieldStringValue = safe + ".pdf"
            case .html: panel.allowedContentTypes = [.html]; panel.nameFieldStringValue = safe + ".html"
            case .markdown:
                if zipMarkdown { panel.allowedContentTypes = [.zip]; panel.nameFieldStringValue = safe + ".zip" }
                else { panel.allowedContentTypes = [NoteFiles.markdownType]; panel.nameFieldStringValue = safe + ".md" }
            }
            let finish: (NSApplication.ModalResponse) -> Void = { response in
                guard response == .OK, let url = panel.url else { return }
                Task { @MainActor in
                    done(await write(options, markdown: markdown, bodyHTML: bodyHTML, note: doc.url, title: title, zip: zipMarkdown, to: url, window: window))
                }
            }
            if let window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
        }
    }

    /// Writes the export to `url` (the save panel's choice, or a test's).
    static func write(_ options: NoteExportOptions, markdown: String, bodyHTML: String, note: URL, title: String,
                      zip: Bool, to url: URL, window: NSWindow?) async -> Result<URL, Error> {
        do {
            switch options.format {
            case .markdown:
                try writeMarkdown(markdown, note: note, to: url, excludeImages: options.excludesImages, zip: zip)
            case .html:
                try Data(page(title: title, body: inlineImages(bodyHTML, note: note), forPrint: false).utf8).write(to: url, options: .atomic)
            case .pdf:
                guard let window else { throw CocoaError(.fileWriteUnknown) }
                let html = page(title: title, body: inlineImages(bodyHTML, note: note), forPrint: true)
                guard let data = await renderPDF(html: html, options: options, window: window) else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: url, options: .atomic)
            }
            return .success(url)
        } catch {
            return .failure(error)
        }
    }

    // MARK: Markdown

    static let imagePattern = #"!\[[^\]]*\]\(([^)]*)\)"#

    static func strippingImages(_ markdown: String) -> String {
        var text = markdown.replacingOccurrences(of: #"(?m)^[ \t]*!\[[^\]]*\]\([^)]*\)[ \t]*\n?"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: imagePattern, with: "", options: .regularExpression)
        return text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
    }

    private static func writeMarkdown(_ markdown: String, note: URL, to url: URL, excludeImages: Bool, zip: Bool) throws {
        if excludeImages || !zip {
            try Data((excludeImages ? strippingImages(markdown) : markdown).utf8).write(to: url, options: .atomic)
            return
        }
        // The note and its images, in a .zip, with links pointing at the copies.
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("groyp-export-\(UUID().uuidString)", isDirectory: true)
        let name = url.deletingPathExtension().lastPathComponent
        let folder = stage.appendingPathComponent(name, isDirectory: true)
        let media = folder.appendingPathComponent("images", isDirectory: true)
        try fm.createDirectory(at: media, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        var text = markdown
        var copied: [String: String] = [:]
        let regex = try NSRegularExpression(pattern: imagePattern)
        for match in regex.matches(in: markdown, range: NSRange(markdown.startIndex..., in: markdown)).reversed() {
            guard let r = Range(match.range(at: 1), in: markdown) else { continue }
            var src = String(markdown[r]).trimmingCharacters(in: .whitespaces)
            if let space = src.range(of: " \"") { src = String(src[..<space.lowerBound]) }
            src = src.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
            guard let file = localFile(src, note: note) else { continue }
            let target: String
            if let done = copied[file.path] { target = done } else {
                var dest = media.appendingPathComponent(file.lastPathComponent)
                var k = 2
                while fm.fileExists(atPath: dest.path) {
                    dest = media.appendingPathComponent("\(file.deletingPathExtension().lastPathComponent) \(k).\(file.pathExtension)")
                    k += 1
                }
                try? fm.copyItem(at: file, to: dest)
                target = "images/" + (dest.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dest.lastPathComponent)
                copied[file.path] = target
            }
            if let whole = Range(match.range(at: 1), in: text) { text.replaceSubrange(whole, with: target) }
        }
        try Data(text.utf8).write(to: folder.appendingPathComponent(name + ".md"))
        var zipError: NSError?
        var thrown: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &zipError) { zipped in
            do {
                if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
                try fm.copyItem(at: zipped, to: url)
            } catch { thrown = error }
        }
        if let error = zipError ?? thrown { throw error }
    }

    /// A note's image address as a file on disk, when it is one.
    static func localFile(_ src: String, note: URL) -> URL? {
        if src.hasPrefix("http:") || src.hasPrefix("https:") || src.hasPrefix("data:") { return nil }
        let decoded = src.removingPercentEncoding ?? src
        let url: URL
        if decoded.hasPrefix("file://"), let u = URL(string: src) { url = u }
        else if decoded.hasPrefix("/") { url = URL(fileURLWithPath: decoded) }
        else { url = URL(fileURLWithPath: decoded, relativeTo: note.deletingLastPathComponent()).standardizedFileURL }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: HTML

    /// Local images become data: URLs, so the HTML file and the PDF carry them.
    static func inlineImages(_ html: String, note: URL) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"(<img\b[^>]*?\bsrc=")([^"]*)(")"#) else { return html }
        var out = html
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).reversed() {
            guard let r = Range(match.range(at: 2), in: html) else { continue }
            let src = String(html[r]).replacingOccurrences(of: "&amp;", with: "&")
            guard let file = localFile(src, note: note), let data = try? Data(contentsOf: file) else { continue }
            let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "image/png"
            if let whole = Range(match.range(at: 2), in: out) {
                out.replaceSubrange(whole, with: "data:\(mime);base64,\(data.base64EncodedString())")
            }
        }
        return out
    }

    static func page(title: String, body: String, forPrint: Bool) -> String {
        let escaped = title.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escaped)</title>
        <style>\(css(forPrint: forPrint))</style>
        </head>
        <body>
        <article>
        <h1 class="title">\(escaped)</h1>
        \(body)
        </article>
        </body>
        </html>
        """
    }

    private static func css(forPrint: Bool) -> String {
        """
        :root { color-scheme: light; }
        * { box-sizing: border-box; }
        html, body { margin: 0; background: #fff; color: #111; }
        body { font: 15px/1.65 -apple-system, BlinkMacSystemFont, "Helvetica Neue", Helvetica, Arial, sans-serif; -webkit-font-smoothing: antialiased; }
        article { max-width: \(forPrint ? "none" : "760px"); margin: 0 auto; padding: \(forPrint ? "0" : "56px 32px 80px"); }
        h1.title { font-size: 2.2em; line-height: 1.2; margin: 0 0 0.8em; }
        h1, h2, h3, h4, h5, h6 { line-height: 1.3; margin: 1.4em 0 0.5em; break-after: avoid; }
        h1 { font-size: 1.7em; } h2 { font-size: 1.38em; } h3 { font-size: 1.16em; } h4, h5, h6 { font-size: 1em; }
        p { margin: 0 0 0.85em; }
        ul, ol { margin: 0 0 0.85em; padding-left: 1.6em; }
        li { margin: 0.15em 0; }
        li > ul, li > ol, ul > ul, ol > ol, ul > ol, ol > ul { margin: 0.15em 0 0; }
        li.task { list-style: none; position: relative; }
        li.task::before { content: "☐"; position: absolute; left: -1.4em; }
        li.task[data-checked="true"]::before { content: "☑"; }
        li.task[data-checked="true"] { color: #777; text-decoration: line-through; }
        blockquote { margin: 0 0 0.85em; padding-left: 14px; border-left: 3px solid #111; color: #444; }
        blockquote p { margin: 0 0 0.4em; }
        a { color: inherit; text-decoration: underline; text-decoration-color: #999; }
        code { font: 0.86em ui-monospace, "SF Mono", Menlo, monospace; background: #f3f3f3; border: 1px solid #e3e3e3; padding: 0.05em 0.3em; }
        pre { margin: 0 0 0.85em; padding: 12px 14px; background: #f6f6f6; border: 1px solid #e3e3e3; font: 0.84em/1.5 ui-monospace, "SF Mono", Menlo, monospace; white-space: pre-wrap; break-inside: avoid; }
        pre code { background: none; border: 0; padding: 0; font-size: inherit; }
        pre.raw { display: none; }
        hr { border: 0; border-top: 1px solid #ddd; margin: 1.5em 0; }
        img { max-width: 100%; break-inside: avoid; }
        table { border-collapse: collapse; margin: 0 0 1em; break-inside: avoid; }
        th, td { border: 1px solid #ddd; padding: 6px 10px; text-align: left; vertical-align: top; }
        th { background: #f6f6f6; }
        del, s { color: #777; }
        """
    }

    // MARK: PDF

    /// Lays the export page out with WebKit's print path at the chosen paper size and scale.
    private static func renderPDF(html: String, options: NoteExportOptions, window: NSWindow) async -> Data? {
        var print = PrintOptions()
        print.paper = options.paper
        print.scale = options.scale
        print.backgroundGraphics = true
        print.headersAndFooters = false
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let size = print.pageSize
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: size.width - 2 * print.margins.points, height: size.height), configuration: config)
        let loader = LoadWaiter()
        web.navigationDelegate = loader
        web.loadHTMLString(html, baseURL: nil)
        await loader.wait()
        // Images are data: URLs; give them a beat to decode before laying out.
        _ = try? await web.evaluateJavaScript("Promise.all(Array.from(document.images).map(i => i.decode().catch(() => 0))).then(() => 1)")
        return await PrintRenderer.layOut(webView: web, window: window, options: print)
    }
}

private final class LoadWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var finished = false

    @MainActor func wait() async {
        if finished { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { done() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { done() }

    private func done() {
        finished = true
        continuation?.resume()
        continuation = nil
    }
}

// MARK: - The dialog

/// Export, drawn inside the window as Groyp Surfer's other dialogs are.
struct NoteExportDialog: View {
    @Environment(\.theme) private var theme
    @Binding var options: NoteExportOptions
    let onCancel: () -> Void
    let onExport: () -> Void
    @State private var scaleText = "100"

    var body: some View {
        ZStack {
            Theme.scrim.ignoresSafeArea()
                .onTapGesture(perform: onCancel)
            ModalCard(title: "Export") {
                VStack(alignment: .leading, spacing: 16) {
                    FieldLabel("Export format") {
                        SegmentedChoice(options: NoteExportOptions.Format.allCases, label: \.label, selection: $options.format)
                    }
                    FieldLabel("Page content") {
                        SegmentedChoice(options: NoteExportOptions.Content.allCases, label: \.label, selection: $options.content)
                    }
                    if options.format == .pdf {
                        FieldLabel("Page format") {
                            SegmentedChoice(options: [.a4, .a3, .letter, .legal, .tabloid] as [PrintOptions.Paper], label: \.label, selection: $options.paper)
                        }
                        FieldLabel("Scale percent") {
                            HStack(spacing: 8) {
                                SettingsField(placeholder: "100", text: $scaleText, mono: true, onSubmit: onExport)
                                    .frame(width: 90)
                                Text("%").font(theme.ui(TypeScale.body)).foregroundStyle(theme.textSecondary)
                            }
                        }
                    }
                    Text(footnote)
                        .font(theme.ui(TypeScale.footnote))
                        .foregroundStyle(theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Spacer()
                        Button("Cancel", action: onCancel)
                            .buttonStyle(SettingsButtonStyle())
                            .keyboardShortcut(.cancelAction)
                        Button { onExport() } label: { Label { Text("Export") } icon: { Icon(.download, size: 13) } }
                            .buttonStyle(SettingsButtonStyle(kind: .primary))
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .onAppear { scaleText = "\(options.scale)" }
        .onChange(of: scaleText) { _, text in
            if let n = Int(text.filter(\.isNumber)) { options.scale = PrintOptions.clampScale(n) }
        }
    }

    private var footnote: String {
        switch options.format {
        case .pdf: "Pages are laid out for printing, in light colors. Links stay clickable."
        case .html: "One .html file that opens in any browser, with images built in."
        case .markdown: options.content == .everything
            ? "The .md file as it is. When the note has images, you get a .zip with the note and its images."
            : "The .md file, without its images."
        }
    }
}

/// Puts the Export dialog over a note page and wires the editor's Export button to it.
struct NoteExportHost: ViewModifier {
    #if DEBUG
    @MainActor static var debugOpenCount = 0
    #endif
    let editor: NoteEditorController
    let store: TabStore
    @State private var showing = false
    @AppStorage("notes.exportFormat") private var lastFormat = NoteExportOptions.Format.pdf.rawValue
    @State private var options = NoteExportOptions()

    func body(content: Content) -> some View {
        content
            .overlay {
                if showing {
                    NoteExportDialog(options: $options, onCancel: { showing = false }, onExport: run)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.12), value: showing)
            .onAppear {
                editor.onExport = { open() }
            }
            .onChange(of: editor.exportRequest) { _, _ in open() }
    }

    private func open() {
        guard editor.document != nil else { return }
        options.format = NoteExportOptions.Format(rawValue: lastFormat) ?? .pdf
        showing = true
        #if DEBUG
        NoteExportHost.debugOpenCount += 1
        #endif
    }

    private func run() {
        showing = false
        lastFormat = options.format.rawValue
        let options = options
        NoteExporter.export(from: editor, options: options, window: store.window ?? editor.webView.window) { result in
            switch result {
            case .success(let url):
                store.post(Notice(text: "Exported “\(url.lastPathComponent)”", symbol: .download, kind: .success, actionTitle: "Show") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                })
            case .failure(let error):
                store.post(Notice(text: "Couldn’t export: \(error.localizedDescription)", symbol: .fileX, kind: .error))
            }
        }
    }
}
