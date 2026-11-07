import AppKit

/// Starts the Grok connector tunnel (outside the sandbox) and reads the URL it publishes.
@MainActor
final class TunnelLauncher: ObservableObject {
    static let shared = TunnelLauncher()

    @Published private(set) var url: String?
    @Published private(set) var detail = "Starting connector…"

    private var poll: Timer?

    private static var tunnelFile: URL {
        AgentServer.statusFile.deletingLastPathComponent().appendingPathComponent("tunnel.json")
    }

    private var hookURL: URL? {
        try? FileManager.default
            .url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("start-grok-tunnel")
    }

    func start() {
        refresh()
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

    func copyURL() {
        guard let url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
    }

    private func refresh() {
        guard let data = try? Data(contentsOf: Self.tunnelFile),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = json["url"] as? String, value.hasPrefix("https://") else { return }
        url = value
        detail = "Paste into Grok → Custom Connector"
    }
}
