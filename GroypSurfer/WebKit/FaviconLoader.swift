import AppKit
import ImageIO
import WebKit

/// Best-effort favicons. WebKit has no public favicon API, so after a page finishes
/// loading we *read* the page's declared `<link rel=icon>` (in an isolated content world,
/// nothing is injected into the page's own JavaScript) and fall back to `/favicon.ico`.
/// Icons are fetched with an ephemeral, cookie-less session, decoded by ImageIO under a pixel
/// cap, and cached in memory only. SVG icons are skipped in favor of the page's PNG or ICO.
@MainActor
final class FaviconLoader {
    static let shared = FaviconLoader()

    private var cache: [String: NSImage] = [:]
    /// Icons by page host, from pages visited this session or fetched for bookmarks.
    private var hostCache: [String: NSImage] = [:]
    private var hostWaiters: [String: [(NSImage?) -> Void]] = [:]
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.timeoutIntervalForRequest = 8
        return URLSession(configuration: c)
    }()

    /// Every declared icon as `[href, rel, type, sizes]`. Swift picks among them (`declaredIcons`).
    private static let script = """
    (() => Array.from(document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"]'))
      .slice(0, 20).map(l => [l.href, l.rel || "", l.type || "", l.getAttribute("sizes") || ""]))()
    """

    /// The declared icons worth fetching, best first, at most three. SVG and mask icons are left out
    /// (ImageIO doesn't decode SVG): a site that lists an SVG first, like grok.com, still gets its
    /// PNG or ICO. Plain `icon` links come before `apple-touch-icon`, and the smallest size of 32 or
    /// more comes first, since icons are drawn at 15 points.
    nonisolated static func declaredIcons(_ links: [[String]], pageHost: String) -> [URL] {
        struct Pick { let url: URL; let touch: Bool; let size: Int; let order: Int }
        var picks: [Pick] = []
        for (i, link) in links.enumerated() where link.count >= 4 {
            let rel = link[1].lowercased(), type = link[2].lowercased()
            guard let url = URL(string: link[0]), mayFetch(url, forPageHost: pageHost),
                  !rel.contains("mask"), !type.contains("svg"),
                  !url.path.lowercased().hasSuffix(".svg"),
                  !link[0].lowercased().hasPrefix("data:image/svg") else { continue }
            let size = link[3].lowercased().split(separator: " ")
                .compactMap { $0.split(separator: "x").first.flatMap { Int($0) } }.max() ?? 32
            picks.append(Pick(url: url, touch: !rel.split(separator: " ").contains("icon"), size: size, order: i))
        }
        func rank(_ size: Int) -> Int { size >= 32 ? size : 10_000 - size }
        var seen = Set<String>()
        return picks
            .sorted { ($0.touch ? 1 : 0, rank($0.size), $0.order) < ($1.touch ? 1 : 0, rank($1.size), $1.order) }
            .map(\.url)
            .filter { seen.insert($0.absoluteString).inserted }
            .prefix(3).map { $0 }
    }

    /// Icon files above this are skipped.
    nonisolated static let maxBytes = 1_000_000
    /// Icons are decoded straight to this size, so a huge or hostile image is never expanded in full.
    nonisolated static let maxPixels = 64

    /// The page's declared icon is fetched only over http(s) or as a data URL, and a public page
    /// may not point the app at a host on this Mac or the local network.
    nonisolated static func mayFetch(_ url: URL, forPageHost pageHost: String) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "data" { return true }
        guard scheme == "http" || scheme == "https", let host = url.host(), !host.isEmpty else { return false }
        if NavigationPolicy.isLocalNetworkHost(host) {
            return NavigationPolicy.isLocalNetworkHost(pageHost)
        }
        return true
    }

    /// ImageIO thumbnail decode with a pixel cap, instead of `NSImage(data:)` on page bytes.
    nonisolated static func decode(_ data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    func loadIcon(for webView: WKWebView, completion: @escaping (NSImage?) -> Void) {
        guard let pageURL = webView.url, let host = pageURL.host(), pageURL.scheme?.hasPrefix("http") == true else {
            completion(nil); return
        }
        webView.evaluateJavaScript(Self.script, in: nil, in: .defaultClient) { [weak self] result in
            guard let self else { return }
            var candidates: [URL] = []
            if case .success(let value) = result, let links = value as? [[String]] {
                candidates = Self.declaredIcons(links, pageHost: host)
            }
            var root = URLComponents()
            root.scheme = pageURL.scheme; root.host = host; root.port = pageURL.port; root.path = "/favicon.ico"
            if let r = root.url { candidates.append(r) }
            self.fetchFirst(candidates) { [weak self] image in
                if let image { self?.hostCache[host.lowercased()] = image }
                completion(image)
            }
        }
    }

    /// The icon for a site that may not be open, such as a bookmark: from a visited page if there was
    /// one this session, else the site's `/favicon.ico` (cookie-less, as above). Local-network hosts are skipped.
    func icon(for pageURL: URL, completion: @escaping (NSImage?) -> Void) {
        guard let host = pageURL.host()?.lowercased(), pageURL.scheme?.hasPrefix("http") == true else {
            completion(nil); return
        }
        if let hit = hostCache[host] { completion(hit); return }
        guard !NavigationPolicy.isLocalNetworkHost(host) else { completion(nil); return }
        if hostWaiters[host] != nil { hostWaiters[host]?.append(completion); return }
        hostWaiters[host] = [completion]
        var root = URLComponents()
        root.scheme = pageURL.scheme; root.host = host; root.port = pageURL.port; root.path = "/favicon.ico"
        fetchFirst(root.url.map { [$0] } ?? []) { [weak self] image in
            guard let self else { return }
            if let image { self.hostCache[host] = image }
            let waiters = self.hostWaiters.removeValue(forKey: host) ?? []
            waiters.forEach { $0(image) }
        }
    }

    private func fetchFirst(_ urls: [URL], completion: @escaping (NSImage?) -> Void) {
        guard let url = urls.first else { completion(nil); return }
        if let hit = cache[url.absoluteString] { completion(hit); return }
        let task = session.dataTask(with: url) { [weak self] data, response, _ in
            let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? (url.scheme == "data")
            let image = (ok && (data?.count ?? 0) < Self.maxBytes) ? data.flatMap { Self.decode($0) } : nil
            Task { @MainActor in
                guard let self else { return }
                if let image, image.isValid, image.size.width > 0 {
                    self.cache[url.absoluteString] = image
                    completion(image)
                } else {
                    self.fetchFirst(Array(urls.dropFirst()), completion: completion)
                }
            }
        }
        task.resume()
    }
}
