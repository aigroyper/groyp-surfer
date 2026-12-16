import Foundation

/// One extension added to a profile, as saved in the profile's `extensions.json`.
///
/// `id` is the extension context's unique identifier, so WebKit keeps the extension's storage
/// under it across launches. Granted and denied permissions are saved here because WebKit only
/// keeps them in memory.
struct ExtensionRecord: Codable, Identifiable, Equatable {
    enum Source: String, Codable {
        /// A Safari web extension inside an app on this Mac (`…/Contents/PlugIns/*.appex`).
        case safari
        /// A folder or .zip the person picked with Load Unpacked, copied into Groyp Surfer's own folder.
        case folder
    }

    var id: String
    var source: Source
    /// The .appex bundle, or the manifest folder inside Groyp Surfer's copy.
    var path: String
    /// What the person chose with Load Unpacked (a folder or .zip), for Reload.
    var origin: String?
    /// Groyp Surfer's copy of an unpacked extension, deleted when it's removed.
    var folder: String?
    var enabled = true
    /// Shown as its own button in the toolbar, not only in the extensions menu.
    var pinned = true
    var grantedPermissions: [String] = []
    var grantedPatterns: [String] = []
    var deniedPermissions: [String] = []
    var deniedPatterns: [String] = []
    var added = Date()
}

/// File and format helpers for extensions. Nothing here touches WebKit, so it is unit tested.
enum ExtensionLibrary {
    /// Safari's extension point. Every Safari web extension's Info.plist names it.
    static let safariExtensionPoint = "com.apple.Safari.web-extension"

    // MARK: Safari extensions on this Mac

    /// Folders searched for apps that carry Safari extensions.
    static var applicationFolders: [URL] {
        var folders = [URL(fileURLWithPath: "/Applications", isDirectory: true)]
        if let home = FileManager.default.urls(for: .applicationDirectory, in: .userDomainMask).first {
            folders.append(home)
        }
        // The sandbox home is the container; the person's own ~/Applications sits outside it.
        let user = URL(fileURLWithPath: NSHomeDirectory()).pathComponents
        if let i = user.firstIndex(of: "Library"), i > 1 {
            let real = NSString.path(withComponents: Array(user[..<i])) as String
            folders.append(URL(fileURLWithPath: real, isDirectory: true).appendingPathComponent("Applications"))
        }
        var seen = Set<String>()
        return folders.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    /// Every Safari web extension bundle inside the apps in `folders` (one level of subfolders too).
    static func safariExtensionBundles(in folders: [URL] = applicationFolders) -> [URL] {
        let fm = FileManager.default
        var apps: [URL] = []
        for folder in folders {
            guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            for item in items {
                if item.pathExtension == "app" {
                    apps.append(item)
                } else if let inner = try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil) {
                    apps.append(contentsOf: inner.filter { $0.pathExtension == "app" })
                }
            }
        }
        var found: [URL] = []
        for app in apps {
            let plugins = app.appendingPathComponent("Contents/PlugIns", isDirectory: true)
            guard let items = try? fm.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil) else { continue }
            for appex in items where appex.pathExtension == "appex" && isSafariWebExtension(appex) {
                found.append(appex)
            }
        }
        return found.sorted { $0.path < $1.path }
    }

    static func isSafariWebExtension(_ appex: URL) -> Bool {
        let info = appex.appendingPathComponent("Contents/Info.plist")
        guard let plist = NSDictionary(contentsOf: info),
              let ext = plist["NSExtension"] as? [String: Any] else { return false }
        return ext["NSExtensionPointIdentifier"] as? String == safariExtensionPoint
    }

    /// The app that carries a Safari extension, for its name in the list.
    static func containingApp(of appex: URL) -> URL? {
        var url = appex
        while url.pathComponents.count > 1 {
            url.deleteLastPathComponent()
            if url.pathExtension == "app" { return url }
        }
        return nil
    }

    // MARK: Where Groyp Surfer keeps unpacked extensions

    static var storageFolder: URL {
        AppSupport.directory.appendingPathComponent("Extensions", isDirectory: true)
    }

    /// A folder whose manifest.json is at its top, or in the one folder inside it (zips often add one).
    static func manifestRoot(in folder: URL) -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: folder.appendingPathComponent("manifest.json").path) { return folder }
        guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])
            .filter({ !$0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent != "__MACOSX" }),
              items.count == 1,
              fm.fileExists(atPath: items[0].appendingPathComponent("manifest.json").path) else { return nil }
        return items[0]
    }

    // MARK: Plain-language permissions

    /// What a permission lets the extension do, in words for the install prompt and the page.
    static func describe(permission: String) -> String {
        switch permission {
        case "tabs": "Read your browsing history"
        case "history": "Read and change your browsing history"
        case "bookmarks": "Read and change your bookmarks"
        case "cookies": "Read and change cookies on sites it can access"
        case "storage", "unlimitedStorage": "Store data on this Mac"
        case "activeTab": "Read and change the current page when you click it"
        case "scripting": "Run scripts on sites it can access"
        case "webNavigation": "See the pages you visit"
        case "webRequest": "See the network requests of sites it can access"
        case "declarativeNetRequest", "declarativeNetRequestWithHostAccess", "declarativeNetRequestFeedback":
            "Block or change content on pages"
        case "contextMenus", "menus": "Add items to the right-click menu"
        case "alarms": "Run tasks on a schedule"
        case "notifications": "Show notifications"
        case "clipboardWrite": "Write to the clipboard"
        case "clipboardRead": "Read the clipboard"
        case "nativeMessaging": "Talk to its app on this Mac"
        default: permission
        }
    }

    /// A match pattern (`*://*.example.com/*`) as a site, or "all websites".
    static func describe(pattern: String) -> String {
        if pattern == "<all_urls>" { return "All websites" }
        guard let range = pattern.range(of: "://") else { return pattern }
        let rest = pattern[range.upperBound...]
        let host = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        if host == "*" || host.isEmpty { return "All websites" }
        return host.hasPrefix("*.") ? String(host.dropFirst(2)) : host
    }

    /// One line summarising site access from a set of patterns.
    static func siteSummary(_ patterns: [String]) -> String? {
        let sites = Array(Set(patterns.map(describe(pattern:)))).sorted()
        if sites.isEmpty { return nil }
        if sites.contains("All websites") { return "Read and change data on all websites" }
        if sites.count <= 3 { return "Read and change data on " + sites.joined(separator: ", ") }
        return "Read and change data on \(sites.prefix(2).joined(separator: ", ")) and \(sites.count - 2) other sites"
    }
}
