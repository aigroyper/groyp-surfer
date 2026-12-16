import Foundation

/// The bearer token a terminal assistant uses to call this browser on localhost.
/// It stays on disk until the user rotates it. It is never put in a URL.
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
        return token
    }
}

/// Local log of assistant tool decisions. Nothing here is uploaded.
/// Entries are kept in memory after the first load, so a decision costs one write, not a read too.
@MainActor
enum AgentAudit {
    struct Entry: Codable, Equatable, Identifiable {
        var id: String
        var time: String
        var tool: String
        var host: String
        var caller: String
        var decision: String
    }

    static var directory: URL = {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("groyp-audit-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        }
        return AppSupport.directory
    }() {
        didSet { cache = nil }
    }

    private static var file: URL { directory.appendingPathComponent("agent-audit.json") }
    private static let cap = 500
    private static let stamp = ISO8601DateFormatter()
    private static var cache: [Entry]?

    static func record(tool: String, host: String, caller: AgentCaller, decision: String) {
        var entries = load()
        entries.append(Entry(id: UUID().uuidString, time: stamp.string(from: Date()), tool: tool, host: host,
                              caller: caller == .panel ? "panel" : "local", decision: decision))
        if entries.count > cap { entries.removeFirst(entries.count - cap) }
        cache = entries
        save(entries)
    }

    static func load() -> [Entry] {
        if let cache { return cache }
        let entries = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        cache = entries
        return entries
    }

    static func clear() {
        cache = []
        try? FileManager.default.removeItem(at: file)
    }

    private static func save(_ entries: [Entry]) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

/// Who is calling the browser tools.
/// `.local` is the loopback MCP used by a terminal assistant.
/// `.panel` is the in-app column. The bridge asks Groyp Surfer to run the tool.
/// Nothing on an HTTP request selects a caller: everything on the loopback listener is `.local`.
enum AgentCaller: Equatable {
    case local
    case panel
}

/// The text placed in the signed-in Grok composer. The page rides along with the question.
/// Text, the selection, and control ids. A screenshot may ride along separately (Grok Build and local models only).
enum AssistantBrief {
    struct Control: Equatable {
        var id: String
        var kind: String
        var label: String
    }

    /// How much of the page text is pasted into the draft. The rest stays on the tab.
    static let pageTextLimit = 4_000
    /// How much of the highlighted text is pasted into the draft.
    static let selectionLimit = 2_000

    static func message(
        question: String,
        title: String?,
        pageURL: String?,
        pageText: String = "",
        selection: String = "",
        controls: [Control]
    ) -> String {
        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pageURL, !pageURL.isEmpty else { return asked }
        var lines = [asked, "", "The user is in Groyp Surfer, looking at this tab:"]
        if let title, !title.isEmpty { lines.append("Title: \(title)") }
        lines.append("URL: \(pageURL)")
        let selected = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        if !selected.isEmpty {
            let slice = selected.count > selectionLimit ? String(selected.prefix(selectionLimit)) + "…" : selected
            lines.append("Selected text:")
            lines.append(slice)
            lines.append("The question is about that selection.")
        }
        let body = pageText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty {
            let slice = body.count > pageTextLimit ? String(body.prefix(pageTextLimit)) + "…" : body
            lines.append("Page text:")
            lines.append(slice)
        }
        if !controls.isEmpty {
            lines.append("Visible controls. Use these ids with the Groyp Surfer panel:")
            for control in controls.prefix(40) {
                lines.append("\(control.id) \(control.kind) \(control.label)")
            }
        }
        lines.append("Use the Groyp Surfer panel to act on that tab. Prefer these ids. After each action, read the page again.")
        return lines.joined(separator: "\n")
    }
}
