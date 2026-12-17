import Foundation
import CoreGraphics
import AppKit

// The new-tab page's logic, kept out of the views so it can be tested: what Return does in the
// search box, which history rows show under Recent, the clock's text and the shortcut grid's slots.

/// What Return does with the new-tab search box's text.
enum NewTabRoute: Equatable {
    /// Hand it to the address bar's logic (`TabStore.submitAddress`): a URL, a file path or a search.
    case address(String)
    /// Send it to the assistant column (`TabStore.sendToAssistant`).
    case assistant(String)

    /// nil for blank text. With "Ask assistant" on, everything goes to the assistant.
    static func route(_ text: String, askAssistant: Bool) -> NewTabRoute? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return askAssistant ? .assistant(trimmed) : .address(trimmed)
    }
}

/// The time on the new-tab page: hour and minute only, 12- or 24-hour as the Mac is set ("9:41 PM").
enum StartClock {
    static func text(_ date: Date, timeZone: TimeZone = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
        date.formatted(Date.FormatStyle(timeZone: timeZone).locale(locale).hour().minute(.twoDigits))
    }
}

/// The few pages listed under Recent on the new tab.
enum StartRecents {
    static let limit = 5

    /// Newest first: web pages only (no groyp:// pages, files or blank pages), each page once.
    /// Two entries count as the same page when their addresses differ only by `www.`, scheme,
    /// a trailing slash or a fragment, or when they share a host and a title.
    static func pick(_ entries: [HistoryEntry], limit: Int = StartRecents.limit) -> [HistoryEntry] {
        var seen = Set<String>()
        var out: [HistoryEntry] = []
        for entry in entries.sorted(by: { $0.lastVisit > $1.lastVisit }) {
            guard out.count < limit else { break }
            guard let scheme = entry.url.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  let host = entry.url.host(), !host.isEmpty else { continue }
            let page = pageKey(entry.url)
            let titled = entry.title.isEmpty ? nil : "\(domain(entry.url))|\(entry.title.lowercased())"
            if seen.contains(page) || titled.map(seen.contains) == true { continue }
            seen.insert(page)
            if let titled { seen.insert(titled) }
            out.append(entry)
        }
        return out
    }

    /// The host without `www.`, as shown on a row ("github.com").
    static func domain(_ url: URL) -> String {
        let host = (url.host() ?? "").lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The title, or the domain for a page that never had one.
    static func title(_ entry: HistoryEntry) -> String {
        let t = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? domain(entry.url) : t
    }

    /// "Just now", "12 min ago", "3 hr ago", "Yesterday", "4 days ago", then a short date.
    static func ago(_ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .autoupdatingCurrent) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "Just now" }
        if seconds < 3_600 { return "\(Int(seconds / 60)) min ago" }
        if calendar.isDate(date, inSameDayAs: now) { return "\(Int(seconds / 3_600)) hr ago" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 1 { return "Yesterday" }
        if days < 7 { return "\(days) days ago" }
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale)
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    private static func pageKey(_ url: URL) -> String {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        c?.fragment = nil
        var path = c?.percentEncodedPath ?? ""
        if path.hasSuffix("/") { path.removeLast() }
        let query = c?.percentEncodedQuery.map { "?" + $0 } ?? ""
        return domain(url) + path + query
    }
}

/// Where each shortcut tile sits. Tiles are a fixed size (from `ShortcutSize`), rows are balanced
/// (13 tiles in two rows are 7 and 6, not 8 and 5) and the last row is centered under the others.
struct ShortcutGridMetrics: Equatable {
    /// Every slot, the add tile included.
    let count: Int
    let item: CGSize
    let spacing: CGSize
    let columns: Int

    static let maxColumns = 8

    init(count: Int, size: ShortcutSize, maxWidth: CGFloat) {
        self.count = max(0, count)
        let tile = size.tile
        // Room for a label wider than the icon box.
        item = CGSize(width: tile + 36, height: tile + 28)
        switch size {
        case .small: spacing = CGSize(width: 8, height: 16)
        case .medium: spacing = CGSize(width: 12, height: 20)
        case .large: spacing = CGSize(width: 16, height: 24)
        }
        let fit = Int((max(maxWidth, item.width) + spacing.width) / (item.width + spacing.width))
        let most = max(1, min(Self.maxColumns, fit))
        let rows = max(1, (self.count + most - 1) / most)
        columns = max(1, min(most, (self.count + rows - 1) / rows))
    }

    var rows: Int { max(1, (count + columns - 1) / columns) }

    var size: CGSize {
        guard count > 0 else { return .zero }
        let used = min(count, columns)
        return CGSize(width: CGFloat(used) * item.width + CGFloat(used - 1) * spacing.width,
                      height: CGFloat(rows) * item.height + CGFloat(rows - 1) * spacing.height)
    }

    /// Slot `index`, in the grid's own coordinates.
    func frame(_ index: Int) -> CGRect {
        let row = index / columns, column = index % columns
        let inRow = min(columns, count - row * columns)
        let lead = CGFloat(columns - max(inRow, 1)) * (item.width + spacing.width) / 2
        return CGRect(x: lead + CGFloat(column) * (item.width + spacing.width),
                      y: CGFloat(row) * (item.height + spacing.height),
                      width: item.width, height: item.height)
    }

    /// The slot among the first `among` under a point, if any. The gaps belong to the nearest slot,
    /// so dragging across them doesn't flicker.
    func index(at point: CGPoint, among: Int) -> Int? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        let n = min(among, count)
        return (0..<n).first { frame($0).insetBy(dx: -spacing.width / 2, dy: -spacing.height / 2).contains(point) }
    }
}

/// Whether a site icon is a dark mark on a see-through background, which would vanish on a black tile.
@MainActor
enum IconTone {
    private static var cache: [ObjectIdentifier: Bool] = [:]

    static func needsLightPlate(_ image: NSImage) -> Bool {
        let key = ObjectIdentifier(image)
        if let hit = cache[key] { return hit }
        let result = image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(needsLightPlate) ?? false
        cache[key] = result
        return result
    }

    /// Drawn down to 16×16: mostly see-through (or with a see-through rim), and what is opaque is dark.
    nonisolated static func needsLightPlate(_ image: CGImage) -> Bool {
        let side = 16
        var px = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &px, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var alphaSum = 0.0, lumSum = 0.0, clear = 0
        for i in stride(from: 0, to: px.count, by: 4) {
            let a = Double(px[i + 3]) / 255
            if a < 0.1 { clear += 1; continue }
            // Premultiplied: divide back out for the color's own lightness.
            let r = Double(px[i]) / 255 / a, g = Double(px[i + 1]) / 255 / a, b = Double(px[i + 2]) / 255 / a
            lumSum += max(r, g, b) * a  // brightness: a saturated red is not dark
            alphaSum += a
        }
        guard alphaSum > 0 else { return false }
        let seeThrough = Double(clear) / Double(side * side) > 0.15
        return seeThrough && lumSum / alphaSum < 0.3
    }
}
