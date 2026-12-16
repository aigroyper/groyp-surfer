import Foundation

/// What a tool touches. This alone decides whether it asks first.
enum AgentAccess: Equatable {
    /// Tab count, selection, stop, opening the column. Never asks.
    case info
    /// Every tab's title and URL. Asks a terminal caller; the column already sees the shared tab.
    case listing
    /// The assistant chat itself. Asks a terminal caller so it can't read or seed the conversation.
    case column
    /// Page content: text, controls, pixels.
    case read
    /// Changes a page or the tab list.
    case act
    /// Acts on the Mac outside the browser (files, commands). Column only, Computer mode only, and
    /// the person approves each call in a native panel that shows exactly what will happen. Never always-allowed.
    case computer
    /// Never runs (`eval`).
    case refused
}

/// One row per tool the assistant can call. The permission gate, the window glow, and the
/// "the column is not a page" check all read this table, so a new tool is declared once.
struct AgentTool: Equatable {
    let name: String
    let access: AgentAccess
    /// Runs inside a tab's page, so `target: "grok"` is refused.
    let pageTool: Bool
    /// Lights the window edge while it runs.
    let watchesWindow: Bool

    static let all: [AgentTool] = [
        AgentTool(name: "status", access: .info, pageTool: false, watchesWindow: false),
        AgentTool(name: "list_tabs", access: .listing, pageTool: false, watchesWindow: false),
        AgentTool(name: "search_history", access: .listing, pageTool: false, watchesWindow: false),
        AgentTool(name: "group_tabs", access: .act, pageTool: false, watchesWindow: true),
        AgentTool(name: "select_tab", access: .info, pageTool: false, watchesWindow: true),
        AgentTool(name: "stop", access: .info, pageTool: false, watchesWindow: true),
        AgentTool(name: "new_tab", access: .act, pageTool: false, watchesWindow: true),
        AgentTool(name: "close_tab", access: .act, pageTool: false, watchesWindow: true),
        AgentTool(name: "navigate", access: .act, pageTool: false, watchesWindow: true),
        AgentTool(name: "back", access: .act, pageTool: false, watchesWindow: true),
        AgentTool(name: "forward", access: .act, pageTool: false, watchesWindow: true),
        AgentTool(name: "reload", access: .act, pageTool: false, watchesWindow: true),
        AgentTool(name: "read_page", access: .read, pageTool: true, watchesWindow: true),
        AgentTool(name: "get_page_text", access: .read, pageTool: true, watchesWindow: true),
        AgentTool(name: "find", access: .read, pageTool: true, watchesWindow: true),
        AgentTool(name: "wait", access: .read, pageTool: true, watchesWindow: true),
        AgentTool(name: "screenshot", access: .read, pageTool: true, watchesWindow: true),
        AgentTool(name: "scroll", access: .act, pageTool: true, watchesWindow: true),
        AgentTool(name: "click", access: .act, pageTool: true, watchesWindow: true),
        AgentTool(name: "type_text", access: .act, pageTool: true, watchesWindow: true),
        AgentTool(name: "select_option", access: .act, pageTool: true, watchesWindow: true),
        AgentTool(name: "batch", access: .act, pageTool: true, watchesWindow: true),
        AgentTool(name: "press_key", access: .act, pageTool: true, watchesWindow: true),
        AgentTool(name: "hover", access: .act, pageTool: true, watchesWindow: true),
        AgentTool(name: "drag", access: .act, pageTool: true, watchesWindow: true),
        AgentTool(name: "upload_file", access: .act, pageTool: true, watchesWindow: true),
        AgentTool(name: "handle_dialog", access: .act, pageTool: true, watchesWindow: true),
        AgentTool(name: "downloads", access: .listing, pageTool: false, watchesWindow: false),
        // Only suggests a watch: the person starts it with the card above the composer (TabWatch.swift),
        // and nothing on the page is read before they do.
        AgentTool(name: "watch_tab", access: .info, pageTool: false, watchesWindow: false),
        AgentTool(name: "list_watches", access: .listing, pageTool: false, watchesWindow: false),
        AgentTool(name: "stop_watch", access: .info, pageTool: false, watchesWindow: false),
        AgentTool(name: "eval", access: .refused, pageTool: true, watchesWindow: false),
        AgentTool(name: "grok_panel", access: .info, pageTool: false, watchesWindow: false),
        AgentTool(name: "ask_grok", access: .column, pageTool: false, watchesWindow: false),
        AgentTool(name: "read_grok", access: .column, pageTool: false, watchesWindow: false),
        AgentTool(name: "create_file", access: .computer, pageTool: false, watchesWindow: false),
        AgentTool(name: "run_command", access: .computer, pageTool: false, watchesWindow: false),
    ]

    private static let byName: [String: AgentTool] = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })

    static func named(_ name: String) -> AgentTool? { byName[name] }
}

/// What "Always allow" granted for one site.
enum AgentGrantKind: String, Codable, Equatable {
    /// Read the page (read_page, get_page_text, find, wait, screenshot) without asking.
    case read
    /// Read and change the page without asking.
    case act
}

/// Sites that skip the ask, for one profile.
struct AgentGrants: Codable, Equatable {
    var reads: Set<String> = []
    var acts: Set<String> = []

    var isEmpty: Bool { reads.isEmpty && acts.isEmpty }
    var hosts: Set<String> { reads.union(acts) }

    /// Stands for every site in `reads`: Settings → Assistant → "Read any page without asking".
    static let everySite = "*"

    /// True when reads of every page are allowed without asking.
    var readsEverySite: Bool { reads.contains(Self.everySite) }

    func allows(_ kind: AgentGrantKind, host: String) -> Bool {
        let key = host.lowercased()
        guard !key.isEmpty else { return false }
        switch kind {
        case .read: return reads.contains(key) || acts.contains(key) || reads.contains(Self.everySite)
        case .act: return acts.contains(key)
        }
    }

    mutating func grant(_ kind: AgentGrantKind, host: String) {
        let key = host.lowercased()
        guard !key.isEmpty else { return }
        switch kind {
        case .read: reads.insert(key)
        case .act: acts.insert(key)
        }
    }

    mutating func revoke(host: String) {
        let key = host.lowercased()
        reads.remove(key)
        acts.remove(key)
    }
}

enum AgentChoice: Equatable {
    case allow
    case deny
    case ask
}

/// What an assistant may do before the person is asked. Every caller uses this gate.
enum AgentPermission {
    static func host(of url: URL?) -> String {
        guard var host = url?.host()?.lowercased(), !host.isEmpty else { return "" }
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        return host
    }

    /// Grant key for a tab with no website: New Tab and Groyp Surfer's own pages share one, local files
    /// another, so "Always allow" can be offered there too. Never equal to a real host (no dots).
    static let newTabKey = "new-tab"
    static let localFilesKey = "local-files"

    /// What a tab's grant is stored under: its site, or one of the keys above when it has none.
    static func grantHost(of url: URL?) -> String {
        let site = host(of: url)
        if !site.isEmpty { return site }
        if url?.isFileURL == true { return localFilesKey }
        return newTabKey
    }

    /// "chase.com" from "https://www.chase.com/login", "Chase.com", or "www.chase.com". Nil when it isn't a site.
    static func siteKey(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), let host = url.host(), host.contains("."),
              host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// True when `host` is a blocked site or one of its subdomains (mail.google.com under google.com).
    static func isBlocked(_ host: String, by sites: [String]) -> Bool {
        let key = host.lowercased()
        guard !key.isEmpty else { return false }
        return sites.contains { key == $0 || key.hasSuffix("." + $0) }
    }

    /// How a grant key reads in a sheet or in Settings.
    static func displayName(_ key: String) -> String {
        switch key {
        case newTabKey: "New Tab pages"
        case localFilesKey: "local files"
        case AgentGrants.everySite: "every site"
        default: key
        }
    }

    /// The grant "Always allow" records for this tool, or nil when it has none to offer.
    static func grantKind(for tool: String) -> AgentGrantKind? {
        switch AgentTool.named(tool)?.access {
        case .read: .read
        case .act: .act
        default: nil
        }
    }

    /// Pure: same inputs, same answer. Unknown tools pass the gate and fail in `perform`.
    /// `mode` is the column's Search / Computer switch; only Computer tools read it.
    static func decide(tool: String, host: String, caller: AgentCaller, grants: AgentGrants,
                       mode: AssistantMode = .search) -> AgentChoice {
        guard let entry = AgentTool.named(tool) else { return tool == "eval" ? .deny : .allow }
        switch entry.access {
        case .refused: return .deny
        case .info: return .allow
        case .listing, .column: return caller == .panel ? .allow : .ask
        case .read: return grants.allows(.read, host: host) ? .allow : .ask
        case .act: return grants.allows(.act, host: host) ? .allow : .ask
        case .computer: return caller == .panel && mode == .computer ? .ask : .deny
        }
    }
}
