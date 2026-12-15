import AppKit
import ImageIO
import WebKit

/// Right-click and link hover. The listener runs in the isolated world, so the page cannot post a
/// fake address. `PageContextMenu` turns the hit into the menu WebKit is about to show.
enum LinkContext {
    static let handlerName = "parallaxLink"
    struct Hit {
        var link: URL?
        var image: URL?
        var selection: String
        var video: Bool
        var linkText: String = ""
        var editable: Bool = false

        /// Nothing under the pointer but the page itself: Chrome's Back / Reload / Save As menu.
        var isPage: Bool { link == nil && image == nil && selection.isEmpty && !video && !editable }
    }

    static let pageSource = """
    (() => {
      if (window.__pxLink) return;
      window.__pxLink = true;
      function abs(value) {
        if (!value) return "";
        try { return new URL(value, document.baseURI).href; } catch (e) { return ""; }
      }
      function post(message) {
        try { webkit.messageHandlers.parallaxLink.postMessage(message); } catch (e) {}
      }
      // The native menu still opens. The app rewrites it from this hit just before it shows.
      document.addEventListener("contextmenu", (event) => {
        const node = event.target;
        const closest = (sel) => (node && node.closest ? node.closest(sel) : null);
        const linkNode = closest("a[href]");
        const imageNode = closest("img");
        const videoNode = closest("video");
        let href = abs(linkNode && linkNode.href);
        if (!/^https?:/i.test(href)) href = "";
        const text = href ? String(linkNode.innerText || linkNode.textContent || "").replace(/\\s+/g, " ").trim().slice(0, 500) : "";
        let image = "";
        if (imageNode) {
          image = abs(imageNode.currentSrc || imageNode.src || "");
          if (/^data:image\\//i.test(image)) {
            if (image.length > 1500000) image = "";
          } else if (!/^https?:/i.test(image)) image = "";
        }
        const selection = String(window.getSelection ? window.getSelection().toString() : "").replace(/\\s+/g, " ").trim().slice(0, 500);
        const editable = !!(closest("input, textarea, select") || (node && node.isContentEditable));
        document.querySelectorAll("[data-px-context]").forEach((item) => item.removeAttribute("data-px-context"));
        if (videoNode) videoNode.setAttribute("data-px-context", "1");
        post({ type: "context", href: href, text: text, image: image, selection: selection,
               video: !!videoNode, editable: editable });
      }, true);
      // Link hover: the window shows the address in a status bubble, like Chrome.
      let hovered = "";
      function hover(href) {
        if (href === hovered) return;
        hovered = href;
        post({ type: "hover", href: href });
      }
      document.addEventListener("mouseover", (event) => {
        const node = event.target;
        const linkNode = node && node.closest ? node.closest("a[href]") : null;
        hover(linkNode ? abs(linkNode.href).slice(0, 2048) : "");
      }, true);
      document.addEventListener("mouseout", (event) => { if (!event.relatedTarget) hover(""); }, true);
      window.addEventListener("pagehide", () => hover(""), true);
    })();
    """

    static var pageScript: WKUserScript {
        WKUserScript(source: pageSource, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)
    }

    static func hit(from body: [String: Any]) -> Hit? {
        guard (body["type"] as? String) ?? "context" == "context" else { return nil }
        let link = webURL(body["href"] as? String)
        let image = imageURL(body["image"] as? String)
        let selection = ((body["selection"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let video = (body["video"] as? Bool) == true
        let text = ((body["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Hit(link: link, image: image, selection: String(selection.prefix(500)), video: video,
                   linkText: link == nil ? "" : String(text.prefix(500)),
                   editable: (body["editable"] as? Bool) == true)
    }

    /// The address a hover message names, or nil when the pointer left the link.
    static func hoverText(from body: [String: Any]) -> String? {
        guard body["type"] as? String == "hover",
              let href = body["href"] as? String, !href.isEmpty else { return nil }
        return String(href.prefix(2048))
    }

    private static func webURL(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    private static func imageURL(_ text: String?) -> URL? {
        if let web = webURL(text) { return web }
        guard let text, text.lowercased().hasPrefix("data:image/"), text.count <= 1_500_000,
              let url = URL(string: text) else { return nil }
        return url
    }

    static func searchTitle(_ text: String) -> String {
        let collapsed = text.replacingOccurrences(of: "\n", with: " ")
        let shown = collapsed.count > 40 ? String(collapsed.prefix(40)) + "…" : collapsed
        return "Search the Web for “\(shown)”"
    }
}

@MainActor
final class LinkMenuActions: NSObject {
    let hit: LinkContext.Hit
    let opener: BrowserTab
    weak var host: TabHost?

    init(hit: LinkContext.Hit, opener: BrowserTab, host: TabHost?) {
        self.hit = hit
        self.opener = opener
        self.host = host
    }

    @objc func openTab(_ sender: Any?) {
        guard let url = hit.link else { return }
        host?.openInNewTab(url, from: opener, select: false)
    }

    @objc func openWindow(_ sender: Any?) {
        guard let url = hit.link else { return }
        host?.openInNewWindow(url)
    }

    @objc func copyLink(_ sender: Any?) {
        guard let url = hit.link else { return }
        copy(url.absoluteString)
    }

    @objc func openImage(_ sender: Any?) {
        guard let url = hit.image, url.scheme != "data" else { return }
        host?.openInNewTab(url, from: opener, select: true)
    }

    @objc func copyImageAddress(_ sender: Any?) {
        guard let url = hit.image, url.scheme != "data" else { return }
        copy(url.absoluteString)
    }

    @objc func copyImage(_ sender: Any?) {
        guard let url = hit.image else { return }
        // Strong capture: the menu releases this object when it closes, before the load finishes.
        let host = self.host
        PageImage.load(url, tor: host?.profile.isTor == true) { data in
            guard let data, let image = PageImage.decode(data) else {
                host?.post(Notice(text: "Couldn’t copy that image", symbol: .image, kind: .error))
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
        }
    }

    @objc func saveImage(_ sender: Any?) {
        guard let url = hit.image else { return }
        if let downloads = host?.downloads, downloads.blocksDownloads { downloads.noteBlocked(url); return }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = PageImage.filename(for: url)
        let window = opener.webView.window
        let source = url.host() ?? "image"
        // Strong captures: the menu releases this object when it closes, before the save finishes.
        let host = self.host
        let tor = host?.profile.isTor == true
        let prompter = host?.prompter
        let write: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let destination = panel.url else { return }
            let save = {
                PageImage.load(url, tor: tor) { data in
                    guard let data else {
                        host?.post(Notice(text: "Couldn’t download that image", symbol: .image, kind: .error))
                        return
                    }
                    do {
                        try data.write(to: destination, options: .atomic)
                        DownloadSafety.applyQuarantine(to: destination, host: source)
                        host?.post(Notice(text: "Saved \(destination.lastPathComponent)", symbol: .image, kind: .success))
                    } catch {
                        host?.post(Notice(text: "Couldn’t save that image", symbol: .image, kind: .error))
                    }
                }
            }
            // An "image" saved as .svg or .html runs script when opened. Ask, Cancel first, like downloads.
            guard DownloadSafety.isDangerous(filename: destination.lastPathComponent), let prompter else {
                save(); return
            }
            prompter.choose(
                title: "Save “\(destination.lastPathComponent)”?",
                message: "This kind of file can run code when opened. Only keep it if you trust \(source).",
                options: ["Cancel", "Save"]
            ) { index in
                if index == 1 { save() }
            }
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: write)
        } else {
            write(panel.runModal())
        }
    }

    @objc func pictureInPicture(_ sender: Any?) {
        PictureInPicture.toggle(in: opener.webView) { [weak self] in
            self?.host?.post(Notice(text: "This video can’t use picture in picture", symbol: .tvPlay, kind: .info))
        }
    }

    @objc func search(_ sender: Any?) {
        let engine = (host as? TabStore)?.settings.searchEngine ?? .default
        guard let url = WebSearch.url(for: hit.selection, engine: engine) else { return }
        host?.openInNewTab(url, from: opener, select: true)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

enum PageImage {
    /// Largest image Copy or Save Image will fetch.
    static let maxBytes = 25_000_000

    static func filename(for url: URL) -> String {
        if url.scheme == "data" { return "image.png" }
        let name = url.lastPathComponent
        if name.isEmpty || name == "/" { return "image" }
        return DownloadSafety.safeFilename(name, fallback: "image")
    }

    /// Cookie-less, cache-less session, so a Private window's image fetch leaves nothing behind and a
    /// page can't make the app send another profile's cookies.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    /// `tor`: the image is on a page in a Tor window, so it is fetched through tor too.
    @MainActor static func load(_ url: URL, tor: Bool = false, completion: @escaping (Data?) -> Void) {
        let scheme = url.scheme?.lowercased()
        if scheme == "data" {
            let data = try? Data(contentsOf: url)
            DispatchQueue.main.async { completion(data) }
            return
        }
        guard scheme == "http" || scheme == "https" else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        let session = tor ? TorLauncher.shared.makeURLSession() : session
        session.dataTask(with: url) { data, response, _ in
            let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
            let sized = (data?.count ?? 0) <= maxBytes
            DispatchQueue.main.async { completion(ok && sized ? data : nil) }
        }.resume()
    }

    /// Decodes page bytes with ImageIO under a pixel cap instead of handing them to NSImage whole.
    static func decode(_ data: Data, maxPixels: Int = 8192) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}
