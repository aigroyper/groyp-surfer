import AppKit
import WebKit

/// Starts the Grok connector tunnel (outside the sandbox) and reads the URL it publishes.
@MainActor
final class TunnelLauncher: ObservableObject {
    static let shared = TunnelLauncher()

    @Published private(set) var url: String?
    @Published private(set) var stable = false
    @Published private(set) var detail = "Starting connector…"
    @Published private(set) var signedIn = false
    @Published private(set) var lastCall: Date?

    private var poll: Timer?

    private static var supportDirectory: URL {
        AgentServer.statusFile.deletingLastPathComponent()
    }

    private static var tunnelFile: URL {
        supportDirectory.appendingPathComponent("tunnel.json")
    }

    private var hookURL: URL? {
        try? FileManager.default
            .url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("start-grok-tunnel")
    }

    func start() {
        refresh()
        refreshAccount()
        if poll == nil {
            poll = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        guard let hook = hookURL, FileManager.default.isExecutableFile(atPath: hook.path),
              let task = try? NSUserUnixTask(url: hook) else {
            if url == nil { detail = "Run scripts/install.sh once, then update from source" }
            return
        }
        task.execute(withArguments: []) { _ in }
    }

    /// Asks the hook to replace the running tunnel. Used after a named-tunnel config is added.
    func restart() {
        let flag = Self.supportDirectory.appendingPathComponent("restart-tunnel")
        try? FileManager.default.createDirectory(at: flag.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("restart".utf8).write(to: flag)
        start()
        detail = "Restarting the connector…"
    }

    func copyURL() {
        guard let url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
    }

    func refreshAccount() {
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
            let noise: Set<String> = ["__cf_bm", "cf_clearance", "_cfuvid", "__cflb"]
            let signed = cookies.contains { cookie in
                let domain = cookie.domain.lowercased()
                let grok = domain == "grok.com" || domain.hasSuffix(".grok.com") || domain == "x.ai" || domain.hasSuffix(".x.ai")
                return grok && !noise.contains(cookie.name)
            }
            Task { @MainActor in self.signedIn = signed }
        }
    }

    private func refresh() {
        if let data = try? Data(contentsOf: Self.supportDirectory.appendingPathComponent("connector.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let stamp = json["lastCall"] as? String {
            lastCall = ISO8601DateFormatter().date(from: stamp)
        }
        guard let data = try? Data(contentsOf: Self.tunnelFile),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = json["url"] as? String, value.hasPrefix("https://") else { return }
        url = value
        stable = json["stable"] as? Bool ?? false
        if stable {
            detail = "This address stays put. Paste it once into Grok → Custom Connector, and name it Parallax."
        } else {
            detail = "This address changes when the quick tunnel restarts. Add a named Cloudflare tunnel to keep it."
        }
    }
}
