import Foundation

/// The bearer token Grok and the local bot use to call this browser.
/// It stays on disk until the user rotates it, so a named tunnel URL survives relaunch.
enum AgentCredential {
    static func loadOrCreate(in directory: URL) -> String {
        let file = directory.appendingPathComponent("token.json")
        if let data = try? Data(contentsOf: file),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let token = json["token"] as? String, token.count >= 16 {
            return token
        }
        return rotate(in: directory)
    }

    @discardableResult
    static func rotate(in directory: URL) -> String {
        let token = UUID().uuidString + UUID().uuidString
        let file = directory.appendingPathComponent("token.json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: ["token": token], options: [.prettyPrinted]) {
            try? data.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        rewriteTunnelToken(token, in: directory)
        return token
    }

    /// Keeps the published connector address pointed at the current token.
    static func rewriteTunnelToken(_ token: String, in directory: URL) {
        let file = directory.appendingPathComponent("tunnel.json")
        guard let data = try? Data(contentsOf: file),
              var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let url = json["url"] as? String,
              var parts = URLComponents(string: url) else { return }
        var items = parts.queryItems ?? []
        if let index = items.firstIndex(where: { $0.name == "token" }) {
            items[index].value = token
        } else {
            items.append(URLQueryItem(name: "token", value: token))
        }
        parts.queryItems = items
        guard let updated = parts.string else { return }
        json["url"] = updated
        if let out = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted]) {
            try? out.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }

    static func recordCall(in directory: URL) {
        let file = directory.appendingPathComponent("connector.json")
        let stamp = ISO8601DateFormatter().string(from: Date())
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: ["lastCall": stamp]) {
            try? data.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }
}

/// Who is calling the browser tools. The local bot is already on this Mac.
/// The tunnel is Grok's cloud, calling through the connector.
/// The panel is the assistant column's CLI, calling through the localhost bridge.
enum AgentCaller: Equatable {
    case local
    case tunnel
    case panel

    /// `X-Parallax-Via` on a tool call. Anything else, including a missing header, is the local bot.
    static func fromViaHeader(_ value: String?) -> AgentCaller {
        switch value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "tunnel": return .tunnel
        case "panel": return .panel
        default: return .local
        }
    }
}

enum AgentChoice: Equatable {
    case allow
    case deny
    case ask
}

/// What a tunnel call is allowed to do before the user is asked.
enum AgentPermission {
    static let mutating: Set<String> = [
        "navigate", "back", "forward", "reload", "new_tab", "close_tab",
        "click", "type_text", "press_key", "eval",
    ]

    static func host(of url: URL?) -> String {
        guard var host = url?.host()?.lowercased(), !host.isEmpty else { return "" }
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        return host
    }

    static func decide(tool: String, caller: AgentCaller, host: String, allowedHosts: Set<String>, tunnelEval: Bool) -> AgentChoice {
        guard caller == .tunnel || caller == .panel else { return .allow }
        guard mutating.contains(tool) else { return .allow }
        if tool == "eval", !tunnelEval { return .deny }
        let key = host.lowercased()
        if !key.isEmpty, allowedHosts.contains(key) { return .allow }
        return .ask
    }
}

/// The text placed in the signed-in Grok composer. The page rides along with the question.
/// Text and control ids only. A screenshot is not attached.
enum GrokPrompt {
    struct Control: Equatable {
        var id: String
        var kind: String
        var label: String
    }

    /// How much of the page text is pasted into the draft. The rest stays on the tab.
    static let pageTextLimit = 4_000

    static func message(question: String, title: String?, pageURL: String?, pageText: String = "", controls: [Control]) -> String {
        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pageURL, !pageURL.isEmpty else { return asked }
        var lines = [asked, "", "The user is in Parallax, looking at this tab:"]
        if let title, !title.isEmpty { lines.append("Title: \(title)") }
        lines.append("URL: \(pageURL)")
        let body = pageText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty {
            let slice = body.count > pageTextLimit ? String(body.prefix(pageTextLimit)) + "…" : body
            lines.append("Page text:")
            lines.append(slice)
        }
        if !controls.isEmpty {
            lines.append("Visible controls. Use these ids with the Parallax connector:")
            for control in controls.prefix(40) {
                lines.append("\(control.id) \(control.kind) \(control.label)")
            }
        }
        lines.append("Use the Parallax connector to act on that tab. Prefer these ids. After each action, read the page again.")
        return lines.joined(separator: "\n")
    }
}
