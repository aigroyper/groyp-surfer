import AppKit
import ImageIO
import WebKit

/// Right-click: link, image, selected text, or a video.
/// The listener runs in the isolated world, so the page cannot post a fake address.
enum LinkContext {
    static let handlerName = "parallaxLink"
    struct Hit {
        var link: URL?
        var image: URL?
        var selection: String
        var video: Bool
    }

    static let pageSource = """
    (() => {
      if (window.__pxLink) return;
      window.__pxLink = true;
      function abs(value) {
        if (!value) return "";
        try { return new URL(value, document.baseURI).href; } catch (e) { return ""; }
      }
      document.addEventListener("contextmenu", (event) => {
        const node = event.target;
        const closest = (sel) => (node && node.closest ? node.closest(sel) : null);
        const linkNode = closest("a[href]");
        const imageNode = closest("img");
        const videoNode = closest("video");
        let href = abs(linkNode && linkNode.href);
        if (!/^https?:/i.test(href)) href = "";
        let image = "";
        if (imageNode) {
          image = abs(imageNode.currentSrc || imageNode.src || "");
          if (/^data:image\\//i.test(image)) {
            if (image.length > 1500000) image = "";
          } else if (!/^https?:/i.test(image)) image = "";
        }
        const selection = String(window.getSelection ? window.getSelection().toString() : "").replace(/\\s+/g, " ").trim().slice(0, 500);
        document.querySelectorAll("[data-px-context]").forEach((item) => item.removeAttribute("data-px-context"));
        if (videoNode) videoNode.setAttribute("data-px-context", "1");
        if (!href && !image && !selection && !videoNode) return;
        event.preventDefault();
        try {
          webkit.messageHandlers.parallaxLink.postMessage({
            type: "context", href: href, image: image, selection: selection, video: !!videoNode
          });
        } catch (e) {}
      }, true);
    })();
    """

    static var pageScript: WKUserScript {
        WKUserScript(source: pageSource, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)
    }

    static func hit(from body: [String: Any]) -> Hit? {
        let link = webURL(body["href"] as? String)
        let image = imageURL(body["image"] as? String)
        let selection = ((body["selection"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let video = (body["video"] as? Bool) == true
        guard link != nil || image != nil || !selection.isEmpty || video else { return nil }
        return Hit(link: link, image: image, selection: String(selection.prefix(500)), video: video)
    }

    @MainActor
    static func present(_ hit: Hit, from opener: BrowserTab, host: TabHost?) {
        let menu = NSMenu()
        let actions = LinkMenuActions(hit: hit, opener: opener, host: host)
        var items: [NSMenuItem] = []
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = actions
            items.append(item)
        }
        if hit.link != nil {
            add("Open Link in New Tab", #selector(LinkMenuActions.openTab(_:)))
            add("Open Link in New Window", #selector(LinkMenuActions.openWindow(_:)))
            add("Copy Link", #selector(LinkMenuActions.copyLink(_:)))
        }
        if hit.image != nil {
            if !items.isEmpty { items.append(.separator()) }
            add("Open Image in New Tab", #selector(LinkMenuActions.openImage(_:)))
            add("Copy Image", #selector(LinkMenuActions.copyImage(_:)))
            add("Save Image…", #selector(LinkMenuActions.saveImage(_:)))
            add("Copy Image Address", #selector(LinkMenuActions.copyImageAddress(_:)))
        }
        if hit.video {
            if !items.isEmpty { items.append(.separator()) }
            add("Picture in Picture", #selector(LinkMenuActions.pictureInPicture(_:)))
        }
        if !hit.selection.isEmpty {
            if !items.isEmpty { items.append(.separator()) }
            add(searchTitle(hit.selection), #selector(LinkMenuActions.search(_:)))
        }
        guard !items.isEmpty else { return }
        menu.items = items
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        _ = actions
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

    private static func searchTitle(_ text: String) -> String {
        let collapsed = text.replacingOccurrences(of: "\n", with: " ")
        let shown = collapsed.count > 40 ? String(collapsed.prefix(40)) + "…" : collapsed
        return "Search the Web for “\(shown)”"
    }
}

@MainActor
private final class LinkMenuActions: NSObject {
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
        PageImage.load(url) { data in
            guard let data, let image = PageImage.decode(data) else {
                host?.post(Notice(text: "Couldn’t copy that image", symbol: "photo", kind: .error))
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
        }
    }

    @objc func saveImage(_ sender: Any?) {
        guard let url = hit.image else { return }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = PageImage.filename(for: url)
        let window = opener.webView.window
        let source = url.host() ?? "image"
        // Strong captures: the menu releases this object when it closes, before the save finishes.
        let host = self.host
        let prompter = host?.prompter
        let write: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let destination = panel.url else { return }
            let save = {
                PageImage.load(url) { data in
                    guard let data else {
                        host?.post(Notice(text: "Couldn’t download that image", symbol: "photo", kind: .error))
                        return
                    }
                    do {
                        try data.write(to: destination, options: .atomic)
                        DownloadSafety.applyQuarantine(to: destination, host: source)
                        host?.post(Notice(text: "Saved \(destination.lastPathComponent)", symbol: "photo", kind: .success))
                    } catch {
                        host?.post(Notice(text: "Couldn’t save that image", symbol: "photo", kind: .error))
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
            self?.host?.post(Notice(text: "This video can’t use picture in picture", symbol: "play.rectangle", kind: .info))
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

    static func load(_ url: URL, completion: @escaping (Data?) -> Void) {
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
