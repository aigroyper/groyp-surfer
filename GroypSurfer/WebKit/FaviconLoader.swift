import AppKit
import ImageIO
import WebKit

/// Best-effort favicons. WebKit has no public favicon API, so after a page finishes
/// loading we *read* the page's declared `<link rel=icon>` (in an isolated content world,
/// nothing is injected into the page's own JavaScript) and fall back to `/favicon.ico`.
/// Icons are fetched with an ephemeral, cookie-less session, decoded by ImageIO under a pixel
/// cap, and cached in memory only. SVG icons are not decoded.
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

    private static let script = """
    (() => {
      const links = Array.from(document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"]'));
      const pick = links.find(l => /icon/.test(l.rel) && !/mask/.test(l.rel)) || links[0];
      return pick ? pick.href : null;
    })()
    """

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
            if case .success(let value) = result, let s = value as? String, let u = URL(string: s),
               Self.mayFetch(u, forPageHost: host) {
                candidates.append(u)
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
