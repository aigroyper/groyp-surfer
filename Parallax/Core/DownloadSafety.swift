import Foundation

/// Extra checks around a file the person saves from a page.
enum DownloadSafety {
    /// Installers, scripts, and saved pages. Cancel is the default in the second confirm.
    static let dangerousExtensions: Set<String> = [
        "dmg", "pkg", "app", "command", "terminal", "tool", "js", "sh", "html", "htm",
    ]

    static func isDangerous(filename: String) -> Bool {
        let ext = (filename as NSString).pathExtension.lowercased()
        return dangerousExtensions.contains(ext)
    }

    /// Host of the page that started the download. The sandbox rewrites
    /// `com.apple.quarantine` and drops anything after the agent name, so the
    /// host is also stored here.
    static let sourceAttribute = "local.parallax.source-host"

    /// Value passed to `setxattr`. macOS may rewrite the flags and drop the host field.
    static func quarantineValue(host: String, at date: Date = Date()) -> String {
        let stamp = String(Int(date.timeIntervalSince1970), radix: 16)
        let who = sanitized(host)
        return "0083;\(stamp);Parallax;\(who)"
    }

    static func sanitized(_ host: String) -> String {
        let clean = host.lowercased().replacingOccurrences(of: ";", with: "_")
        return clean.isEmpty ? "download" : clean
    }

    /// Marks a finished download so Gatekeeper still sees it as coming from the internet.
    @discardableResult
    static func applyQuarantine(to url: URL, host: String, at date: Date = Date()) -> Bool {
        let who = sanitized(host)
        let quarantineWrote = setAttribute("com.apple.quarantine", quarantineValue(host: host, at: date), on: url)
        let hostWrote = setAttribute(sourceAttribute, who, on: url)
        return hostWrote && (quarantineWrote || readAttribute("com.apple.quarantine", on: url) != nil)
    }

    static func readQuarantine(_ url: URL) -> String? {
        readAttribute("com.apple.quarantine", on: url)
    }

    static func readSourceHost(_ url: URL) -> String? {
        readAttribute(sourceAttribute, on: url)
    }

    private static func setAttribute(_ name: String, _ value: String, on url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return value.withCString { bytes in
                setxattr(path, name, bytes, strlen(bytes), 0, 0) == 0
            }
        }
    }

    private static func readAttribute(_ name: String, on url: URL) -> String? {
        var buffer = [CChar](repeating: 0, count: 512)
        let count = url.withUnsafeFileSystemRepresentation { path -> Int in
            guard let path else { return -1 }
            return getxattr(path, name, &buffer, buffer.count, 0, 0)
        }
        guard count > 0 else { return nil }
        return String(bytes: buffer.prefix(count).map { UInt8(bitPattern: $0) }, encoding: .utf8)
    }
}
