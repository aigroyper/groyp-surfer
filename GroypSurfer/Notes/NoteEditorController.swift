import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Drives the block editor page (Notes/Editor) for one Notes tab or one Markdown file tab.
///
/// The page is served from the app bundle through the `groyp-notes:` scheme, in a web view with
/// no website data, so it can't reach the network or any site's storage. Images in a note are read
/// through the same scheme from the notes folder.
@MainActor
final class NoteEditorController: NSObject, ObservableObject {
    static let scheme = "groyp-notes"

    struct Document: Equatable {
        let id: Int
        var url: URL
        /// A file opened from Finder, outside the notes folder.
        let external: Bool
        /// What is on disk as far as this editor knows: what it read or last wrote.
        var text: String
    }

    let webView: WKWebView
    @Published private(set) var document: Document?
    @Published var error: String?
    weak var store: TabStore?
    let library: NotesLibrary
    /// The editor renamed or moved its note (title edited). The page updates its selection.
    var onMoved: ((URL) -> Void)?
    /// The page's Export button (or ⌘⇧E).
    var onExport: (() -> Void)?
    /// Bumped to open the Export dialog from outside the page (the sidebar's Export…).
    @Published var exportRequest = 0
    /// A relative link to another note was opened.
    var onOpenNote: ((URL) -> Void)?

    private var ready = false
    private var queued: [String] = []
    private var nextID = 1
    private var themeKey = ""
    private var fileWatch: DispatchSourceFileSystemObject?
    private var watchedURL: URL?
    private var cancellables: Set<AnyCancellable> = []

    /// `dataStore`: a Tor window's store, so pictures in a note opened there load through tor.
    init(library: NotesLibrary = .shared, dataStore: WKWebsiteDataStore? = nil) {
        self.library = library
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore ?? .nonPersistent()
        config.suppressesIncrementalRendering = true
        config.preferences.isTextInteractionEnabled = true
        let handler = NoteSchemeHandler()
        config.setURLSchemeHandler(handler, forURLScheme: Self.scheme)
        let content = WKUserContentController()
        config.userContentController = content
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        handler.controller = self
        content.add(WeakMessageHandler(self), name: "notes")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsMagnification = true
        #if DEBUG
        if #available(macOS 13.3, *) { webView.isInspectable = true }
        #endif
        webView.load(URLRequest(url: URL(string: "\(Self.scheme)://editor/NoteEditor.html")!))

        library.changedPaths
            .sink { [weak self] paths in self?.filesChanged(paths) }
            .store(in: &cancellables)
    }

    deinit {
        fileWatch?.cancel()
    }

    // MARK: Opening

    /// Shows a note. Saves the one on screen first.
    func open(_ url: URL, focus: String? = nil) {
        if let document, document.url.standardizedFileURL == url.standardizedFileURL { return }
        let external = !library.contains(url)
        guard let text = library.read(url) else {
            error = "Groyp Surfer can’t read \(url.lastPathComponent)."
            document = nil
            return
        }
        error = nil
        let doc = Document(id: nextID, url: url, external: external, text: text)
        nextID += 1
        document = doc
        if external { watch(url) } else { stopWatchingFile() }
        if !external { library.lastOpened = url }
        call("notes.load", [
            "docId": doc.id,
            "markdown": text,
            "base": baseURL(for: url),
            "title": url.deletingPathExtension().lastPathComponent,
            "titleEditable": !external,
            "focus": focus ?? NSNull(),
        ])
    }

    /// No note: an empty, inert page.
    func close() {
        flush()
        document = nil
        stopWatchingFile()
        call("notes.load", ["docId": -1, "markdown": "", "base": "", "title": "", "titleEditable": false])
    }

    func flush() {
        guard ready else { return }
        webView.evaluateJavaScript("notes.flush()", completionHandler: nil)
    }

    func openFind() {
        webView.window?.makeFirstResponder(webView)
        call("notes.openFind", nil)
    }

    func focusEditor() {
        webView.window?.makeFirstResponder(webView)
        call("notes.focus", nil)
    }

    private func baseURL(for url: URL) -> String {
        let dir = url.deletingLastPathComponent().path
        let encoded = dir.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dir
        return "\(Self.scheme)://file\(encoded)/"
    }

    // MARK: Theme

    func applyTheme(_ tokens: ThemeTokens, fonts: ThemeFonts) {
        let hex: (ColorRole) -> String = { Self.hex(tokens.nsColor($0)) }
        let accent = tokens.nsColor(.accent).usingColorSpace(.sRGB) ?? .black
        let lum = 0.2126 * accent.redComponent + 0.7152 * accent.greenComponent + 0.0722 * accent.blueComponent
        let body = Self.css(font: fonts.body, slot: "Body")
        let mono = Self.css(font: fonts.mono, slot: "Mono")
        let vars: [String: String] = [
            "bg": hex(.window), "text": hex(.text), "text2": hex(.textSecondary), "text3": hex(.textTertiary),
            "stroke": hex(.stroke), "surface": hex(.surface), "hover": hex(.surfaceHover), "accent": hex(.accent),
            "accent-ink": lum > 0.55 ? "#000000" : "#ffffff",
            "radius": "\(Int(tokens.spec.cornerRadius))px",
            "font": body.family + ", -apple-system, BlinkMacSystemFont, sans-serif",
            "mono": mono.family + ", ui-monospace, Menlo, monospace",
            "size": "\(Int((16 * fonts.scale).rounded()))px",
        ]
        let key = vars.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ";")
        guard key != themeKey else { return }
        themeKey = key
        call("notes.setTheme", vars)
        let faces = [body.face, mono.face].compactMap { $0 }.joined(separator: "\n")
        let js = "(()=>{let s=document.getElementById('px-fonts');if(!s){s=document.createElement('style');s.id='px-fonts';document.head.appendChild(s)}s.textContent=\(Self.json(faces))})()"
        run(js)
    }

    /// CSS for a theme font. Groyp Surfer's bundled faces are served to the page by the notes scheme,
    /// since the page's process can't see fonts the app registered for itself.
    private static func css(font: FontChoice, slot: String) -> (family: String, face: String?) {
        switch font {
        case .bundled(let name):
            let files = [Typeface.openSans: "OpenSans-Variable.ttf", Typeface.aldrich: "Aldrich-Regular.ttf", Typeface.geistMono: "GeistMono-Variable.ttf"]
            guard let file = files[name] else { return ("-apple-system", nil) }
            let family = "PX \(slot)"
            return ("\"\(family)\"", "@font-face{font-family:\"\(family)\";src:url(\"\(scheme)://editor/\(file)\");font-weight:300 800;}")
        case .family(let family): return ("\"\(family.replacingOccurrences(of: "\"", with: ""))\"", nil)
        case .system: return ("-apple-system", nil)
        case .systemRounded: return ("ui-rounded", nil)
        case .systemSerif: return ("ui-serif, \"New York\", Georgia", nil)
        case .systemMono: return ("ui-monospace", nil)
        }
    }

    private static func hex(_ color: NSColor) -> String {
        guard let c = color.usingColorSpace(.sRGB) else { return "#000000" }
        let r = Int((c.redComponent * 255).rounded()), g = Int((c.greenComponent * 255).rounded()), b = Int((c.blueComponent * 255).rounded())
        if c.alphaComponent < 0.999 {
            return String(format: "rgba(%d,%d,%d,%.3f)", r, g, b, c.alphaComponent)
        }
        return String(format: "#%02x%02x%02x", r, g, b)
    }

    // MARK: JavaScript

    private func call(_ function: String, _ argument: Any?) {
        let arg = argument.map { Self.json($0) } ?? ""
        run("\(function)(\(arg))")
    }

    private func run(_ js: String) {
        if ready { webView.evaluateJavaScript(js, completionHandler: nil) } else { queued.append(js) }
    }

    private static func json(_ value: Any) -> String {
        if let s = value as? String {
            let data = (try? JSONSerialization.data(withJSONObject: [s], options: [.fragmentsAllowed])) ?? Data("[\"\"]".utf8)
            let text = String(decoding: data, as: UTF8.self)
            return String(text.dropFirst().dropLast())
        }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }

    /// For tests and automation: the editor's current Markdown.
    func currentMarkdown() async -> String? {
        try? await webView.evaluateJavaScript("notes.markdown()") as? String
    }

    func evaluate(_ js: String) async -> Any? {
        try? await webView.evaluateJavaScript(js)
    }

    // MARK: Messages from the page

    fileprivate func received(_ body: [String: Any]) {
        let type = body["type"] as? String ?? ""
        if type == "ready" {
            ready = true
            let pending = queued
            queued = []
            for js in pending { webView.evaluateJavaScript(js, completionHandler: nil) }
            return
        }
        let id = body["docId"] as? Int
        switch type {
        case "changed":
            guard let id, var doc = document, doc.id == id, let markdown = body["markdown"] as? String else { return }
            guard markdown != doc.text else { return }
            do {
                try library.write(markdown, to: doc.url)
                doc.text = markdown
                document = doc
                error = nil
            } catch {
                self.error = "Couldn’t save \(doc.url.lastPathComponent): \(error.localizedDescription)"
            }
        case "rename":
            guard let id, var doc = document, doc.id == id, !doc.external, let title = body["title"] as? String,
                  let node = library.node(for: doc.url) else { return }
            do {
                let url = try library.rename(node, to: title)
                doc.url = url
                document = doc
                library.lastOpened = url
                call("notes.renamed", ["docId": doc.id, "title": url.deletingPathExtension().lastPathComponent, "base": baseURL(for: url)])
                onMoved?(url)
            } catch {
                self.error = "Couldn’t rename: \(error.localizedDescription)"
            }
        case "openLink":
            guard let href = body["href"] as? String else { return }
            openLink(href, background: body["background"] as? Bool ?? false)
        case "pickImage":
            pickImage(after: body["afterId"] as? String, replace: body["replaceId"] as? String)
        case "saveImage":
            guard let data = (body["data"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return }
            saveImage(data, name: body["name"] as? String ?? "image.png", after: body["afterId"] as? String)
        case "export":
            onExport?()
        case "copy":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(body["text"] as? String ?? "", forType: .string)
            store?.post(Notice(text: "Copied code", symbol: .copy, kind: .success))
        default:
            break
        }
    }

    private func openLink(_ href: String, background: Bool) {
        guard let doc = document else { return }
        if let url = URL(string: href), let scheme = url.scheme?.lowercased() {
            if scheme == "http" || scheme == "https" {
                if let store, let tab = store.selectedTab { store.openInNewTab(url, from: tab, select: !background) }
                return
            }
            if scheme == "mailto" { NSWorkspace.shared.open(url); return }
            if scheme == "file", NoteFiles.isMarkdown(url) { onOpenNote?(url); return }
            return
        }
        // A relative link: another note, if it is one.
        let path = href.split(separator: "#", maxSplits: 1).first.map(String.init) ?? href
        let decoded = path.removingPercentEncoding ?? path
        let target = URL(fileURLWithPath: decoded, relativeTo: doc.url.deletingLastPathComponent()).standardizedFileURL
        if NoteFiles.isMarkdown(target), FileManager.default.fileExists(atPath: target.path) {
            onOpenNote?(target)
        } else if FileManager.default.fileExists(atPath: target.path), library.contains(target) {
            NSWorkspace.shared.activateFileViewerSelecting([target])
        }
    }

    private func pickImage(after: String?, replace: String?) {
        guard let doc = document else { return }
        guard !doc.external else {
            store?.post(Notice(text: "Images can be added to notes in your notes folder", symbol: .image, kind: .info))
            return
        }
        let panel = NSOpenPanel()
        panel.title = "Add Image"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
            self?.saveImage(data, name: url.lastPathComponent, after: after, replace: replace)
        }
        if let window = webView.window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    private func saveImage(_ data: Data, name: String, after: String?, replace: String? = nil) {
        guard let doc = document else { return }
        guard !doc.external else {
            store?.post(Notice(text: "Images can be added to notes in your notes folder", symbol: .image, kind: .info))
            return
        }
        do {
            let link = try library.saveAttachment(data, name: name, for: doc.url)
            call("notes.insertImage", ["src": link, "alt": "", "afterId": (after as Any?) ?? NSNull(), "replaceId": (replace as Any?) ?? NSNull()])
        } catch {
            self.error = "Couldn’t save the image: \(error.localizedDescription)"
        }
    }

    // MARK: Changes on disk

    private func filesChanged(_ paths: [String]) {
        guard let doc = document, !doc.external else { return }
        let mine = doc.url.standardizedFileURL.resolvingSymlinksInPath().path
        guard paths.contains(where: { URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath().path == mine }) else { return }
        reloadIfChanged()
    }

    private func reloadIfChanged() {
        guard var doc = document else { return }
        guard FileManager.default.fileExists(atPath: doc.url.path) else {
            // Moved or deleted outside Groyp Surfer. The tree has the truth; keep what is on screen.
            return
        }
        guard let text = library.read(doc.url), text != doc.text else { return }
        doc.text = text
        document = doc
        call("notes.replace", ["docId": doc.id, "markdown": text])
    }

    /// A file outside the notes folder: watch it alone, the only thing the sandbox lets us see.
    private func watch(_ url: URL) {
        stopWatchingFile()
        let fd = Darwin.open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let events = source.data
                self.reloadIfChanged()
                // Editors that save by replacing the file end this watch; watch the new file.
                if events.contains(.rename) || events.contains(.delete), let url = self.watchedURL {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                        guard let self, self.document?.url == url else { return }
                        self.watch(url)
                        self.reloadIfChanged()
                    }
                }
            }
        }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        fileWatch = source
        watchedURL = url
    }

    private func stopWatchingFile() {
        fileWatch?.cancel()
        fileWatch = nil
        watchedURL = nil
    }

    /// Files the page may load: the editor itself, and files in the notes folder or beside the open file.
    fileprivate func mayRead(_ url: URL) -> Bool {
        if library.contains(url) { return true }
        guard let doc = document, doc.external else { return false }
        return url.standardizedFileURL.deletingLastPathComponent().path == doc.url.standardizedFileURL.deletingLastPathComponent().path
    }
}

extension NoteEditorController: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        if url.scheme == Self.scheme, navigationAction.targetFrame?.isMainFrame == true,
           url.host() == "editor", webView.url == nil || url.path().hasSuffix("NoteEditor.html") {
            return .allow
        }
        if url.scheme == Self.scheme { return .allow }
        // A link the page didn't handle (or a drop): send web links to a tab, never load them here.
        if navigationAction.navigationType == .linkActivated { openLink(url.absoluteString, background: false) }
        return .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        webView.reload()
        if let doc = document {
            document = nil
            open(doc.url)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { openLink(url.absoluteString, background: false) }
        return nil
    }
}

/// Keeps WebKit's strong reference to the message handler from holding the controller alive.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: NoteEditorController?
    init(_ target: NoteEditorController) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        MainActor.assumeIsolated { target?.received(body) }
    }
}

/// Serves the editor's own files from the bundle, and note images from disk.
final class NoteSchemeHandler: NSObject, WKURLSchemeHandler {
    weak var controller: NoteEditorController?
    private static let editorFiles: Set<String> = [
        "NoteEditor.html", "NoteEditor.css", "NoteEditor.js", "NoteMarkdown.js",
        "OpenSans-Variable.ttf", "Aldrich-Regular.ttf", "GeistMono-Variable.ttf",
    ]

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return fail(task) }
        MainActor.assumeIsolated {
            var data: Data?
            var file: URL?
            if url.host() == "editor" {
                let name = url.lastPathComponent
                if Self.editorFiles.contains(name) {
                    let ns = name as NSString
                    file = Bundle.main.url(forResource: ns.deletingPathExtension, withExtension: ns.pathExtension)
                }
            } else if url.host() == "file" {
                let path = url.path(percentEncoded: false)
                let candidate = URL(fileURLWithPath: path).standardizedFileURL
                if controller?.mayRead(candidate) == true { file = candidate }
            }
            if let file { data = try? Data(contentsOf: file) }
            guard let data, let file else { return fail(task) }
            let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            let type = file.pathExtension == "js" ? "text/javascript" : file.pathExtension == "css" ? "text/css" : mime
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": type + (type.hasPrefix("text/") ? "; charset=utf-8" : ""),
                                                          "Content-Length": "\(data.count)", "Cache-Control": "no-store"])!
            task.didReceive(response)
            task.didReceive(data)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    private func fail(_ task: WKURLSchemeTask) {
        task.didFailWithError(URLError(.fileDoesNotExist))
    }
}

/// Hosts the controller's web view in SwiftUI.
struct NoteEditorView: NSViewRepresentable {
    let controller: NoteEditorController

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        let web = controller.webView
        web.translatesAutoresizingMaskIntoConstraints = false
        web.removeFromSuperview()
        container.addSubview(web)
        NSLayoutConstraint.activate([
            web.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            web.topAnchor.constraint(equalTo: container.topAnchor),
            web.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if controller.webView.superview !== nsView {
            controller.webView.removeFromSuperview()
            controller.webView.frame = nsView.bounds
            controller.webView.autoresizingMask = [.width, .height]
            nsView.addSubview(controller.webView)
        }
    }
}
