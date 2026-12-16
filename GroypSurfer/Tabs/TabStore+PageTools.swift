import AppKit
import UniformTypeIdentifiers
import WebKit

/// Chrome's page tools: View Page Source, Save Page As, and Developer Tools.
extension TabStore {
    /// The selected tab when it shows a web page (not the start page or a browser page).
    var pageToolTab: BrowserTab? {
        guard let tab = selectedTab, !tab.isStartPage, tab.internalPage == nil else { return nil }
        return tab
    }

    /// Chrome's Name Window: the name becomes the window's title (Window menu, Mission Control).
    /// An empty name goes back to the default title.
    func nameWindow() {
        prompter.textInput(title: "Name this window", message: "The name shows in the Window menu and in Mission Control.",
                           defaultText: windowName ?? "") { [weak self] name in
            guard let self, let name else { return }
            self.setWindowName(name)
        }
    }

    func setWindowName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        windowName = trimmed.isEmpty ? nil : String(trimmed.prefix(80))
        window?.title = AppModel.windowTitle(for: self)
    }

    /// ⌥⌘I / ⌥⌘J: Web Inspector for the selected page.
    func showDeveloperTools(console: Bool = false) {
        guard let tab = pageToolTab else { return }
        if !WebInspector.show(tab.webView, console: console) {
            post(Notice(text: "Developer tools aren’t available on this page", symbol: .hammer, kind: .info))
        }
    }

    /// ⌥⌘U: opens the page's source in a new tab next to it. Like Chrome, the document is
    /// requested again (with this profile's cookies, in a session that keeps nothing). When that
    /// fails, the page as WebKit currently holds it is shown instead.
    func viewSource(of tab: BrowserTab? = nil) {
        guard let tab = tab ?? pageToolTab, !tab.isStartPage else { return }
        let pageURL = tab.url ?? tab.displayURL
        let show: (String) -> Void = { [weak self] source in
            guard let self else { return }
            let html = ViewSource.html(source: source, pageURL: pageURL)
            let sourceTab = self.newTab(select: true, after: tab, focusAddressBar: false)
            sourceTab.webView.loadHTMLString(html, baseURL: nil)
        }
        let fallback: () -> Void = { [weak self, weak tab] in
            tab?.webView.createWebArchiveData { result in
                MainActor.assumeIsolated {
                    if case .success(let data) = result, let source = ViewSource.mainResourceText(fromArchive: data) {
                        show(source)
                    } else {
                        self?.post(Notice(text: "Couldn’t read this page’s source",
                                          symbol: .code, kind: .error))
                    }
                }
            }
        }
        // A Tor window shows the copy WebKit holds: requesting the page again would go out
        // directly, with the Tor session's cookies.
        guard !isTor, let pageURL, ["http", "https"].contains(pageURL.scheme?.lowercased() ?? "") else { fallback(); return }
        let webView = tab.webView
        webView.evaluateJavaScript("navigator.userAgent") { agent, _ in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                ViewSource.fetch(pageURL, cookies: cookies, userAgent: agent as? String) { text in
                    if let text { show(text) } else { fallback() }
                }
            }
        }
    }

    /// Save Page As: a Web Archive keeps images and styles; choosing .html saves the document only.
    func savePageAs(_ tab: BrowserTab? = nil) {
        guard let tab = tab ?? pageToolTab, !tab.isStartPage else { return }
        if downloads.blocksDownloads { downloads.noteBlocked(nil); return }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.webArchive, .html]
        panel.allowsOtherFileTypes = false
        let base = DownloadSafety.safeFilename(tab.displayTitle, fallback: "page")
        panel.nameFieldStringValue = base + ".webarchive"
        let source = tab.url?.host() ?? "page"
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self, weak tab] response in
            guard response == .OK, let destination = panel.url, let tab else { return }
            tab.webView.createWebArchiveData { result in
                MainActor.assumeIsolated {
                    guard case .success(let archive) = result else {
                        self?.post(Notice(text: "Couldn’t save this page", symbol: .download, kind: .error))
                        return
                    }
                    let htmlOnly = destination.pathExtension.lowercased().hasPrefix("htm")
                    let data = htmlOnly ? ViewSource.mainResourceData(fromArchive: archive) : archive
                    do {
                        guard let data else { throw CocoaError(.fileWriteUnknown) }
                        try data.write(to: destination, options: .atomic)
                        DownloadSafety.applyQuarantine(to: destination, host: source)
                        self?.post(Notice(text: "Saved \(destination.lastPathComponent)", symbol: .circleCheck, kind: .success))
                    } catch {
                        self?.post(Notice(text: "Couldn’t save this page", symbol: .download, kind: .error))
                    }
                }
            }
        }
        if let window = window ?? tab.webView.window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }
}

/// Builds the View Page Source document. Pure, so it is tested without a web view.
enum ViewSource {
    /// Sources larger than this are cut, with a note at the end.
    static let maxCharacters = 5_000_000

    /// Requests `url` again with the given cookies. The session is ephemeral and keeps no cache
    /// or cookies afterwards, so a Private window's source fetch leaves nothing behind.
    static func fetch(_ url: URL, cookies: [HTTPCookie], userAgent: String?,
                      completion: @escaping @MainActor (String?) -> Void) {
        let config = URLSessionConfiguration.ephemeral
        // Cookies go in by header only; nothing the response sets is kept.
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        var request = URLRequest(url: url)
        let matching = cookies.filter { cookie in
            guard let host = url.host()?.lowercased() else { return false }
            let domain = cookie.domain.lowercased()
            let bare = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
            let hostMatches = host == bare || host.hasSuffix("." + bare)
            let pathMatches = url.path.isEmpty || url.path.hasPrefix(cookie.path) || cookie.path == "/"
            return hostMatches && pathMatches && (!cookie.isSecure || url.scheme == "https")
        }
        for (field, value) in HTTPCookie.requestHeaderFields(with: matching) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        if let userAgent { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        let session = URLSession(configuration: config)
        session.dataTask(with: request) { data, response, _ in
            let http = response as? HTTPURLResponse
            let ok = http.map { (200..<400).contains($0.statusCode) } ?? false
            let text: String? = {
                guard ok, let data, data.count <= 20_000_000 else { return nil }
                return Self.text(from: data, encodingName: http?.textEncodingName)
            }()
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(text) } }
            session.finishTasksAndInvalidate()
        }.resume()
    }

    /// The document bytes inside a WebKit web archive.
    static func mainResourceData(fromArchive archive: Data) -> Data? {
        guard let plist = try? PropertyListSerialization.propertyList(from: archive, format: nil) as? [String: Any],
              let main = plist["WebMainResource"] as? [String: Any] else { return nil }
        return main["WebResourceData"] as? Data
    }

    static func mainResourceText(fromArchive archive: Data) -> String? {
        guard let plist = try? PropertyListSerialization.propertyList(from: archive, format: nil) as? [String: Any],
              let main = plist["WebMainResource"] as? [String: Any],
              let data = main["WebResourceData"] as? Data else { return nil }
        return text(from: data, encodingName: main["WebResourceTextEncodingName"] as? String)
    }

    static func text(from data: Data, encodingName: String?) -> String {
        if let name = encodingName {
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf != kCFStringEncodingInvalidId {
                let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
                if let text = String(data: data, encoding: encoding) { return text }
            }
        }
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for ch in text {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(ch)
            }
        }
        return out
    }

    /// Chrome-style numbered lines. The document runs no script: a CSP allows inline style only,
    /// and every character of the source is escaped.
    static func html(source: String, pageURL: URL?) -> String {
        var text = source
        var cut = false
        if text.count > maxCharacters {
            text = String(text.prefix(maxCharacters))
            cut = true
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var rows = ""
        rows.reserveCapacity(text.utf8.count + lines.count * 40)
        for (index, line) in lines.enumerated() {
            let trimmed = line.hasSuffix("\r") ? line.dropLast() : line
            rows += "<tr><td class=\"n\">\(index + 1)</td><td class=\"c\">\(escape(String(trimmed)))</td></tr>\n"
        }
        if cut {
            rows += "<tr><td class=\"n\"></td><td class=\"c note\">Source cut at \(maxCharacters) characters.</td></tr>\n"
        }
        let title = escape("view-source:" + (pageURL?.absoluteString ?? ""))
        return """
        <!doctype html>
        <html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <title>\(title)</title>
        <style>
        :root { color-scheme: light dark; }
        body { margin: 0; font: 12px/1.45 ui-monospace, SFMono-Regular, Menlo, monospace; }
        table { border-collapse: collapse; }
        td { vertical-align: top; padding: 0 8px; }
        td.n { text-align: right; color: GrayText; user-select: none; -webkit-user-select: none;
               border-right: 1px solid color-mix(in srgb, GrayText 35%, transparent); min-width: 3ch; }
        td.c { white-space: pre-wrap; word-break: break-all; }
        .note { color: GrayText; font-style: italic; }
        </style></head><body><table>
        \(rows)</table></body></html>
        """
    }
}
