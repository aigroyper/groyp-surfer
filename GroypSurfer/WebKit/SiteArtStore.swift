import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// Art for a New Tab shortcut card: the site's share image (og:image / twitter:image), its
/// largest touch icon or favicon, and a brand color (its `theme-color`, else the icon's average).
struct SiteArt: Equatable {
    var hero: NSImage?
    var icon: NSImage?
    var brand: RGBA?

    var isEmpty: Bool { hero == nil && icon == nil && brand == nil }
}

/// What a page's `<head>` declares about itself.
struct SiteMetadata: Equatable {
    /// og:image, then twitter:image, in page order, resolved against the page.
    var images: [URL] = []
    /// `<link rel=apple-touch-icon|icon>`, largest declared size first.
    var icons: [URL] = []
    var themeColor: RGBA?

    /// Reads `<meta>` and `<link>` tags up to `</head>`. A regex scan, not a DOM: enough for the
    /// handful of tags we need, and nothing on the page runs.
    static func parse(html: String, base: URL) -> SiteMetadata {
        var head = html
        if let end = html.range(of: "</head", options: .caseInsensitive) { head = String(html[..<end.lowerBound]) }
        var meta = SiteMetadata()
        var og: [URL] = [], twitter: [URL] = []
        var icons: [(URL, Int)] = []
        for tag in matches(#"<(meta|link)\b[^>]*>"#, in: head) {
            let attrs = attributes(tag)
            if tag.lowercased().hasPrefix("<meta") {
                let key = (attrs["property"] ?? attrs["name"] ?? "").lowercased()
                guard let content = attrs["content"], !content.isEmpty else { continue }
                switch key {
                case "og:image", "og:image:url", "og:image:secure_url":
                    if let u = resolve(content, base) { og.append(u) }
                case "twitter:image", "twitter:image:src":
                    if let u = resolve(content, base) { twitter.append(u) }
                case "theme-color":
                    // A light/dark pair: take the first one we can read.
                    if meta.themeColor == nil { meta.themeColor = color(content) }
                default: break
                }
            } else {
                let rel = (attrs["rel"] ?? "").lowercased().split(separator: " ").map(String.init)
                guard rel.contains("apple-touch-icon") || rel.contains("apple-touch-icon-precomposed") || rel.contains("icon"),
                      !rel.contains("mask-icon"), let href = attrs["href"], let u = resolve(href, base) else { continue }
                if u.pathExtension.lowercased() == "svg" || (attrs["type"] ?? "").contains("svg") { continue }
                let touch = rel.contains { $0.hasPrefix("apple-touch-icon") }
                let declared = (attrs["sizes"] ?? "").lowercased().split(separator: " ")
                    .compactMap { Int($0.split(separator: "x").first ?? "") }.max() ?? (touch ? 180 : 16)
                icons.append((u, declared))
            }
        }
        meta.images = unique(og + twitter)
        meta.icons = unique(icons.enumerated().sorted { a, b in
            a.element.1 != b.element.1 ? a.element.1 > b.element.1 : a.offset < b.offset
        }.map(\.element.0))
        return meta
    }

    private static func matches(_ pattern: String, in s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    static func attributes(_ tag: String) -> [String: String] {
        guard let re = try? NSRegularExpression(pattern: #"([a-zA-Z_:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#) else { return [:] }
        let ns = tag as NSString
        var out: [String: String] = [:]
        for m in re.matches(in: tag, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: m.range(at: 1)).lowercased()
            let value = (2...4).lazy.map { m.range(at: $0) }.first { $0.location != NSNotFound }.map { ns.substring(with: $0) } ?? ""
            if out[name] == nil { out[name] = decodeEntities(value) }
        }
        return out
    }

    private static func decodeEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#38;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#x2F;", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func resolve(_ s: String, _ base: URL) -> URL? {
        guard let u = URL(string: s, relativeTo: base)?.absoluteURL,
              let scheme = u.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
        return u
    }

    private static func unique(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.filter { seen.insert($0.absoluteString).inserted }
    }

    /// `#rgb`, `#rrggbb` or `rgb(r, g, b)`.
    static func color(_ s: String) -> RGBA? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        if t.hasPrefix("#") {
            var hex = String(t.dropFirst())
            if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
            return hex.count == 6 ? RGBA(hex: hex) : nil
        }
        if t.hasPrefix("rgb") {
            let parts = t.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }
                .split { $0 == "," || $0 == " " || $0 == "/" }.compactMap { Double($0) }
            guard parts.count >= 3 else { return nil }
            return RGBA(r: parts[0] / 255, g: parts[1] / 255, b: parts[2] / 255)
        }
        return nil
    }
}

/// Fetches and caches `SiteArt` for New Tab shortcuts. Privacy: only the shortcut's own site is
/// asked (its page, then the image and icon URLs that page declares, or its `/apple-touch-icon.png`
/// and `/favicon.ico`), never a favicon service. Requests are ephemeral and cookie-less. Results
/// live in Application Support/Parallax/SiteArt and are refreshed every two weeks.
@MainActor
final class SiteArtStore: ObservableObject {
    static let shared = SiteArtStore()

    @Published private(set) var art: [String: SiteArt] = [:]

    /// Good results are checked again after this long, empty ones sooner.
    nonisolated static let refreshAfter: TimeInterval = 14 * 86_400
    nonisolated static let retryEmptyAfter: TimeInterval = 3 * 86_400
    nonisolated static let maxPageBytes = 2_000_000
    nonisolated static let maxImageBytes = 6_000_000
    nonisolated static let heroPixels = 1_200
    nonisolated static let iconPixels = 256
    /// Share images narrower than this are logos, not banners.
    nonisolated static let minHeroWidth = 300

    private var attempted = Set<String>()
    private let directory: URL
    private let userAgent: String

    init(directory: URL = AppSupport.directory.appendingPathComponent("SiteArt", isDirectory: true)) {
        self.directory = directory
        userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) "
            + WebViewFactory.applicationNameForUserAgent
    }

    nonisolated static func key(for url: URL) -> String {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        c?.fragment = nil
        let host = (c?.host ?? "").lowercased()
        let s = host + (c?.percentEncodedPath ?? "") + (c?.percentEncodedQuery.map { "?" + $0 } ?? "")
        return SHA256.hash(data: Data(s.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    func art(for url: URL) -> SiteArt? { art[Self.key(for: url)] }

    /// Shows what's on disk at once, then refreshes in the background if it is due.
    func request(_ url: URL) {
        let key = Self.key(for: url)
        guard !attempted.contains(key) else { return }
        attempted.insert(key)
        guard let host = url.host(), url.scheme?.hasPrefix("http") == true,
              !NavigationPolicy.isLocalNetworkHost(host) else { return }
        let record = loadRecord(key)
        if let record { art[key] = loadArt(key, record) }
        if let record {
            let age = Date().timeIntervalSince(record.fetchedAt)
            let found = record.hasHero || record.hasIcon || record.brand != nil
            if age < (found ? Self.refreshAfter : Self.retryEmptyAfter) { return }
        }
        let dir = directory, ua = userAgent
        Task.detached(priority: .utility) {
            guard let fetched = await Self.fetch(url, userAgent: ua) else { return }  // offline: keep what we had
            let rec = Self.save(fetched, key: key, in: dir)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.art[key] = SiteArt(hero: fetched.hero.map(Self.image), icon: fetched.icon.map(Self.image),
                                        brand: rec.brand.flatMap { RGBA(hex: $0) })
            }
        }
    }

    // MARK: Fetch

    struct Fetched { var hero: CGImage?; var icon: CGImage?; var brand: RGBA? }

    private nonisolated static func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.timeoutIntervalForRequest = 10
        c.timeoutIntervalForResource = 25
        return URLSession(configuration: c)
    }

    /// nil when the site could not be reached at all (so a cached result is kept).
    nonisolated static func fetch(_ url: URL, userAgent: String) async -> Fetched? {
        let session = session()
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        let pageURL = http.url ?? url
        var meta = SiteMetadata()
        if (200..<300).contains(http.statusCode), data.count <= maxPageBytes,
           !NavigationPolicy.isLocalNetworkHost(pageURL.host() ?? "") {
            let html = String(decoding: data.prefix(maxPageBytes), as: UTF8.self)
            meta = SiteMetadata.parse(html: html, base: pageURL)
        }
        var out = Fetched()
        for u in meta.images.prefix(3) {
            if let img = await image(u, session: session, userAgent: userAgent, maxPixels: heroPixels),
               img.width >= minHeroWidth { out.hero = img; break }
        }
        var root = URLComponents()
        root.scheme = pageURL.scheme; root.host = pageURL.host(); root.port = pageURL.port
        let fallbacks = ["/apple-touch-icon.png", "/favicon.ico"].compactMap { p -> URL? in root.path = p; return root.url }
        for u in Array(meta.icons.prefix(3)) + fallbacks {
            if let img = await image(u, session: session, userAgent: userAgent, maxPixels: iconPixels) {
                out.icon = img; break
            }
        }
        out.brand = meta.themeColor ?? out.icon.flatMap(averageColor)
        return out
    }

    private nonisolated static func image(_ url: URL, session: URLSession, userAgent: String, maxPixels: Int) async -> CGImage? {
        guard !NavigationPolicy.isLocalNetworkHost(url.host() ?? "") else { return nil }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              data.count <= maxImageBytes, !NavigationPolicy.isLocalNetworkHost(http.url?.host() ?? "") else { return nil }
        return decode(data, maxPixels: maxPixels)
    }

    /// ImageIO thumbnail decode with a pixel cap, so a huge image is never expanded in full.
    nonisolated static func decode(_ data: Data, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              img.width > 0, img.height > 0 else { return nil }
        return img
    }

    /// Mean of the opaque pixels.
    nonisolated static func averageColor(_ image: CGImage) -> RGBA? {
        let side = 24
        var px = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &px, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var r = 0.0, g = 0.0, b = 0.0, w = 0.0
        for i in stride(from: 0, to: px.count, by: 4) {
            let a = Double(px[i + 3]) / 255
            guard a > 0.5 else { continue }
            let pr = Double(px[i]) / 255 / a, pg = Double(px[i + 1]) / 255 / a, pb = Double(px[i + 2]) / 255 / a
            // Near-white and near-black pixels are usually background, not brand.
            let lum = 0.299 * pr + 0.587 * pg + 0.114 * pb
            let weight = (lum > 0.94 || lum < 0.04) ? 0.05 : 1
            r += pr * weight; g += pg * weight; b += pb * weight; w += weight
        }
        guard w > 0 else { return nil }
        return RGBA(r: r / w, g: g / w, b: b / w)
    }

    // MARK: Disk

    struct Record: Codable {
        var fetchedAt: Date
        var brand: String?
        var hasHero: Bool
        var hasIcon: Bool
    }

    private func loadRecord(_ key: String) -> Record? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(key + ".json")) else { return nil }
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return try? d.decode(Record.self, from: data)
    }

    private func loadArt(_ key: String, _ r: Record) -> SiteArt {
        func img(_ suffix: String) -> NSImage? {
            (try? Data(contentsOf: directory.appendingPathComponent(key + suffix)))
                .flatMap { Self.decode($0, maxPixels: Self.heroPixels) }.map(Self.image)
        }
        return SiteArt(hero: r.hasHero ? img("-hero.jpg") : nil, icon: r.hasIcon ? img("-icon.png") : nil,
                       brand: r.brand.flatMap { RGBA(hex: $0) })
    }

    nonisolated static func save(_ f: Fetched, key: String, in dir: URL) -> Record {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let hero = dir.appendingPathComponent(key + "-hero.jpg"), icon = dir.appendingPathComponent(key + "-icon.png")
        let rec = Record(fetchedAt: Date(), brand: f.brand?.hex,
                         hasHero: f.hero.map { write($0, to: hero, type: .jpeg) } ?? false,
                         hasIcon: f.icon.map { write($0, to: icon, type: .png) } ?? false)
        if !rec.hasHero { try? FileManager.default.removeItem(at: hero) }
        if !rec.hasIcon { try? FileManager.default.removeItem(at: icon) }
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        try? e.encode(rec).write(to: dir.appendingPathComponent(key + ".json"), options: .atomic)
        return rec
    }

    private nonisolated static func write(_ image: CGImage, to url: URL, type: UTType) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }

    nonisolated static func image(_ cg: CGImage) -> NSImage {
        NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}
