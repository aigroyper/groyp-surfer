import AppKit
import Foundation
import Network

/// One line in the assistant column.
struct PanelTranscript: Equatable {
    struct Item: Equatable, Identifiable {
        enum Role: Equatable { case user, assistant, tool, thought, error }
        var id: String
        var role: Role
        var text: String
        var turnID: String
        var toolName: String = ""
        var toolDetail: String = ""
        var toolState: String = ""
        var open = false
        /// Grok model and effort used for this question. Empty on tool and reply lines.
        var model: String = ""
        var effort: String = ""
        /// The question was already the page brief, so running it again must not wrap it a second time.
        var verbatim: Bool = false
        /// Names of the images and files sent with this question. Not saved with the chat.
        var attachments: [String] = []
        /// The images sent with this question, as small previews. Their names are not in `attachments`.
        /// Not saved with the chat.
        var thumbnails: [SentImage] = []

        var line: String { toolDetail.isEmpty ? toolName : "\(toolName) \(toolDetail)" }
    }

    /// A preview of an image that went with a question.
    struct SentImage: Equatable {
        var name: String
        var image: NSImage
    }

    /// One exchange: the person's bubble, the browser actions it caused, and the reply.
    struct Turn: Equatable, Identifiable {
        var id: String
        var user: Item?
        var tools: [Item] = []
        var messages: [Item] = []
        var thoughts: [Item] = []
        /// Failures for this exchange (bridge down, CLI refused, timed out). Shown apart from the reply.
        var errors: [Item] = []
        var started: Date?
        var ended: Date?

        /// Assistant prose for this exchange, in the order it arrived. Reasoning is not part of the reply.
        var responseText: String {
            messages.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
        }

        /// Reasoning the model streamed before or between the reply.
        var thoughtText: String {
            thoughts.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
        }

        var hasActions: Bool { !tools.isEmpty }
        var hasThoughts: Bool { !thoughtText.isEmpty }

        /// "4.7 · Low" or "Opus · High" when this question recorded a CLI model.
        var launchLabel: String? { launchLabel(backend: "") }

        func launchLabel(backend: String) -> String? {
            guard let model = user?.model, !model.isEmpty else { return nil }
            return PanelLaunch.label(backend: backend, model: model, effort: user?.effort ?? "")
        }
    }

    struct Span: Equatable {
        var started: Date
        var ended: Date?
    }

    var items: [Item] = []
    var sessionID = ""
    /// Stable id for a chat that has not received a CLI session yet.
    var archiveID = ""
    /// When each turn started and, once the bridge finishes it, when it ended.
    var spans: [String: Span] = [:]
    /// Tokens and cost per turn, from the bridge's "usage" event (AssistantUsage.swift).
    var usage: [String: PanelUsage] = [:]
    /// How long each turn's reply and reasoning streamed, for tokens per second.
    var streaming: [String: PanelStreamClock] = [:]
    private var assistantCount = 0
    private var toolCount = 0
    private var thoughtCount = 0

    var text: String {
        items.map { item in
            switch item.role {
            case .user, .assistant, .thought, .error: return item.text
            case .tool: return item.toolState == "denied" ? "Denied" : item.line
            }
        }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    mutating func appendUser(_ text: String, turn: String, model: String = "", effort: String = "", verbatim: Bool = false,
                             attachments: [String] = [], thumbnails: [SentImage] = []) {
        if spans[turn] == nil { spans[turn] = Span(started: Date()) }
        items.append(Item(
            id: "\(turn)-user", role: .user, text: text, turnID: turn,
            model: model, effort: effort, verbatim: verbatim, attachments: attachments, thumbnails: thumbnails
        ))
    }

    /// Exchanges in arrival order. Actions stay on the turn so the column can fold them.
    func turns() -> [Turn] {
        var order: [String] = []
        var byID: [String: Turn] = [:]
        for item in items {
            var turn = byID[item.turnID] ?? Turn(id: item.turnID, started: spans[item.turnID]?.started,
                                                  ended: spans[item.turnID]?.ended)
            if byID[item.turnID] == nil { order.append(item.turnID) }
            switch item.role {
            case .user: turn.user = item
            case .tool: turn.tools.append(item)
            case .assistant: turn.messages.append(item)
            case .thought: turn.thoughts.append(item)
            case .error: turn.errors.append(item)
            }
            byID[item.turnID] = turn
        }
        return order.compactMap { byID[$0] }
    }

    mutating func apply(_ event: PanelBridgeEvent) {
        switch event {
        case .text(let id, let delta):
            guard !delta.isEmpty else { return }
            streaming[id, default: PanelStreamClock()].tick()
            if let index = items.lastIndex(where: { $0.turnID == id && $0.role == .assistant && $0.open }) {
                items[index].text += delta
            } else {
                assistantCount += 1
                items.append(Item(id: "\(id)-a-\(assistantCount)", role: .assistant, text: delta, turnID: id, open: true))
            }
        case .thought(let id, let delta):
            guard !delta.isEmpty else { return }
            streaming[id, default: PanelStreamClock()].tick()
            if spans[id] == nil { spans[id] = Span(started: Date()) }
            if let index = items.lastIndex(where: { $0.turnID == id && $0.role == .thought }) {
                items[index].text += delta
            } else {
                thoughtCount += 1
                items.append(Item(id: "\(id)-r-\(thoughtCount)", role: .thought, text: delta, turnID: id, open: true))
            }
        case .tool(let id, let name, let detail, let state):
            closeAssistant(id)
            if let index = items.lastIndex(where: {
                $0.turnID == id && $0.role == .tool && $0.toolName == name && $0.toolState == "running"
                    && ($0.toolDetail == detail || detail.isEmpty || $0.toolDetail.isEmpty)
            }) {
                items[index].toolState = state
                if !detail.isEmpty { items[index].toolDetail = detail }
            } else {
                toolCount += 1
                items.append(Item(id: "\(id)-t-\(toolCount)", role: .tool, text: "", turnID: id,
                                   toolName: name, toolDetail: detail, toolState: state))
            }
        case .done(let id, let session):
            if !session.isEmpty { sessionID = session }
            for index in items.indices where items[index].turnID == id { items[index].open = false }
            finish(id)
        case .error(let id, let text):
            closeAssistant(id)
            assistantCount += 1
            items.append(Item(id: "\(id)-e-\(assistantCount)", role: .error, text: text, turnID: id))
            finish(id)
        }
    }

    private mutating func finish(_ id: String) {
        let now = Date()
        if var span = spans[id] {
            if span.ended == nil { span.ended = now }
            spans[id] = span
        } else {
            spans[id] = Span(started: now, ended: now)
        }
    }

    private mutating func closeAssistant(_ id: String) {
        if let index = items.lastIndex(where: { $0.turnID == id && $0.role == .assistant && $0.open }) {
            items[index].open = false
        }
    }

    static func restored(from chat: AssistantChat) -> PanelTranscript {
        var transcript = PanelTranscript()
        transcript.sessionID = chat.sessionID
        transcript.archiveID = chat.id
        for (index, turn) in chat.turns.enumerated() {
            let id = "restored-\(index)"
            transcript.appendUser(turn.question, turn: id, model: turn.model, effort: turn.effort, verbatim: turn.verbatim)
            transcript.apply(.text(id: id, delta: turn.answer))
            transcript.apply(.done(id: id, sessionID: chat.sessionID))
        }
        return transcript
    }
}

/// Messages the panel bridge uses for a tool that must run inside the app.
/// “Worked for 11s” / “Working for 3s” on a folded action row.
enum PanelWorkLabel {
    static func phrase(started: Date?, ended: Date?, now: Date, working: Bool) -> String {
        guard let started else { return working ? "Working…" : "Worked" }
        let end = working ? now : (ended ?? now)
        let seconds = max(0, Int(end.timeIntervalSince(started).rounded()))
        if working && seconds < 1 { return "Working…" }
        let shown = (!working && seconds < 1) ? 1 : seconds
        return working ? "Working for \(clock(shown))" : "Worked for \(clock(shown))"
    }

    static func clock(_ seconds: Int) -> String {
        let seconds = max(0, seconds)
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        let rest = seconds % 60
        if rest == 0 { return "\(minutes)m" }
        return "\(minutes)m \(rest)s"
    }
}

enum PanelBridge {
    static func toolCall(in object: [String: Any]) -> (id: String, name: String, arguments: [String: Any])? {
        guard (object["type"] as? String) == "tool_call" else { return nil }
        return (
            object["id"] as? String ?? "",
            object["name"] as? String ?? "",
            object["arguments"] as? [String: Any] ?? [:]
        )
    }

    static func toolResult(id: String, token: String, result: [String: Any]) -> [String: Any] {
        ["type": "tool_result", "id": id, "token": token, "result": result]
    }
}

enum PanelBridgeEvent: Equatable {
    case text(id: String, delta: String)
    case thought(id: String, delta: String)
    case tool(id: String, name: String, detail: String, state: String)
    case done(id: String, sessionID: String)
    case error(id: String, text: String)

    var id: String {
        switch self {
        case .text(let id, _), .thought(let id, _), .tool(let id, _, _, _), .done(let id, _), .error(let id, _):
            return id
        }
    }

    static func parse(_ object: [String: Any]) -> PanelBridgeEvent? {
        let id = object["id"] as? String ?? ""
        switch object["type"] as? String {
        case "text":
            return .text(id: id, delta: object["delta"] as? String ?? "")
        case "thought":
            return .thought(id: id, delta: object["delta"] as? String ?? "")
        case "tool":
            return .tool(id: id, name: object["name"] as? String ?? "", detail: object["detail"] as? String ?? "",
                          state: object["state"] as? String ?? "running")
        case "done":
            return .done(id: id, sessionID: object["session"] as? String ?? "")
        case "error":
            return .error(id: id, text: object["text"] as? String ?? "")
        default:
            return nil
        }
    }
}

/// One saved assistant chat. The column shows these under New chat and does not resume one on launch.
struct AssistantChat: Codable, Identifiable, Equatable {
    struct Turn: Codable, Equatable {
        var question: String
        var answer: String
        var model: String
        var effort: String
        var verbatim: Bool
    }

    var id: String
    var backend: String
    var title: String
    var sessionID: String
    var model: String
    var effort: String
    var updated: Date
    var turns: [Turn]

    static func capture(
        backend: String,
        sessionID: String,
        model: String,
        effort: String,
        transcript: PanelTranscript
    ) -> AssistantChat? {
        guard AssistantCLI.isCLI(backend) || backend == "local" else { return nil }
        let turns = transcript.turns().compactMap { turn -> Turn? in
            guard let question = turn.user?.text.trimmingCharacters(in: .whitespacesAndNewlines), !question.isEmpty else {
                return nil
            }
            let answer = String(turn.responseText.prefix(20_000))
            guard !answer.isEmpty else { return nil }
            return Turn(
                question: String(question.prefix(20_000)),
                answer: answer,
                model: turn.user?.model ?? "",
                effort: turn.user?.effort ?? "",
                verbatim: turn.user?.verbatim ?? false
            )
        }
        guard let first = turns.first else { return nil }
        let id = sessionID.isEmpty ? transcript.archiveID : sessionID
        guard !id.isEmpty else { return nil }
        return AssistantChat(
            id: id, backend: backend, title: title(from: first.question), sessionID: sessionID,
            model: model, effort: effort, updated: Date(), turns: turns
        )
    }

    static func title(from question: String) -> String {
        let line = question.split(whereSeparator: \.isNewline).first.map(String.init) ?? question
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Chat" }
        if trimmed.count <= 64 { return trimmed }
        return String(trimmed.prefix(64)) + "…"
    }
}

/// Models and efforts the column may pass to `grok --model` and `--reasoning-effort`.
enum GrokLaunch {
    struct Choice: Equatable, Identifiable {
        var id: String
        var label: String
    }

    static let defaultModel = "grok-4.7"
    /// Ids from `grok models` on Grok Build 1.0.77. Used until the bridge reports the installed CLI's list.
    static let builtIn: [Choice] = [
        Choice(id: "grok-4.7", label: "4.7"),
        Choice(id: "grok-4.7-build-fast", label: "4.7 Fast"),
        Choice(id: "grok-4.6", label: "4.6"),
        Choice(id: "grok-4.5", label: "4.5"),
    ]
    /// What `grok models` listed on this Mac, from panel.json. Empty until the bridge has asked.
    static var discovered: [Choice] = []

    static var models: [Choice] { discovered.isEmpty ? builtIn : discovered }

    /// Turns ids from the bridge into menu choices, keeping the short labels for known ids.
    static func choices(fromIDs ids: [String]) -> [Choice] {
        var seen = Set<String>()
        return ids.filter { isWellFormed($0) && seen.insert($0).inserted }.map { id in
            builtIn.first { $0.id == id } ?? Choice(id: id, label: String(id.dropFirst("grok-".count)))
        }
    }

    /// The bridge checks the id again before passing `--model`.
    static func isWellFormed(_ id: String) -> Bool {
        id.hasPrefix("grok-") && id.count <= 64
            && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" }
    }
    /// Every effort `grok --reasoning-effort` accepts. Empty id omits the flag and keeps the model's own.
    static let allEfforts: [Choice] = [
        Choice(id: "", label: "Default"),
        Choice(id: "minimal", label: "Minimal"),
        Choice(id: "low", label: "Low"),
        Choice(id: "medium", label: "Medium"),
        Choice(id: "high", label: "High"),
        Choice(id: "xhigh", label: "Extra high"),
        Choice(id: "max", label: "Max"),
    ]
    /// What Grok 4.x models take (models_cache.json on 1.0.77), until the bridge reports each model's list.
    static let builtInEfforts = ["low", "medium", "high", "xhigh"]
    /// Each model's efforts from Grok's model cache, via panel.json `grok_efforts`.
    static var discoveredEfforts: [String: [String]] = [:]

    /// Default plus what this model takes.
    static func efforts(model: String) -> [Choice] {
        let supported = discoveredEfforts[model] ?? builtInEfforts
        return allEfforts.filter { $0.id.isEmpty || supported.contains($0.id) }
    }

    /// The old list for callers without a model: the default model's efforts.
    static var efforts: [Choice] { efforts(model: defaultModel) }

    /// panel.json `grok_efforts`: {model: [{id, label, default}]}.
    static func parseEfforts(_ raw: Any?) -> [String: [String]] {
        guard let map = raw as? [String: Any] else { return [:] }
        var out: [String: [String]] = [:]
        for (model, list) in map where isWellFormed(model) {
            let ids = (list as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
                .filter { id in allEfforts.contains { $0.id == id && !id.isEmpty } }
            if !ids.isEmpty { out[model] = ids }
        }
        return out
    }

    /// A known id, or one the installed CLI listed. A saved id survives a launch before the bridge reports.
    static func model(_ id: String) -> String? {
        if builtIn.contains(where: { $0.id == id }) || discovered.contains(where: { $0.id == id }) { return id }
        return nil
    }

    static func effort(_ id: String) -> String? {
        allEfforts.contains(where: { $0.id == id }) ? id : nil
    }

    static func modelLabel(_ id: String) -> String {
        models.first { $0.id == id }?.label ?? builtIn.first { $0.id == id }?.label
            ?? (isWellFormed(id) ? String(id.dropFirst("grok-".count)) : "4.7")
    }

    static func effortLabel(_ id: String) -> String {
        allEfforts.first { $0.id == id }?.label ?? "Default"
    }
}

/// Models and efforts the column may pass to `claude --model` and `--effort`.
enum ClaudeLaunch {
    typealias Choice = GrokLaunch.Choice

    /// Omits `--model`, so Claude Code uses its own configured model.
    static let defaultModel = "default"
    /// Aliases `claude --model` accepts on Claude Code 2.1.319. Each resolves to the latest model in its family.
    static let models: [Choice] = [
        Choice(id: "default", label: "Default"),
        Choice(id: "fable", label: "Fable"),
        Choice(id: "opus", label: "Opus"),
        Choice(id: "sonnet", label: "Sonnet"),
        Choice(id: "haiku", label: "Haiku"),
    ]
    /// Values `claude --effort` accepts. Empty id omits the flag.
    static let efforts: [Choice] = [
        Choice(id: "", label: "Default"),
        Choice(id: "low", label: "Low"),
        Choice(id: "medium", label: "Medium"),
        Choice(id: "high", label: "High"),
        Choice(id: "xhigh", label: "Extra high"),
        Choice(id: "max", label: "Max"),
    ]

    static func model(_ id: String) -> String? {
        models.contains(where: { $0.id == id }) ? id : nil
    }

    static func effort(_ id: String) -> String? {
        efforts.contains(where: { $0.id == id }) ? id : nil
    }

    static func modelLabel(_ id: String) -> String {
        models.first { $0.id == id }?.label ?? "Default"
    }

    static func effortLabel(_ id: String) -> String {
        efforts.first { $0.id == id }?.label ?? "Default"
    }
}

/// Models and efforts the column may pass to `codex exec --model` and `model_reasoning_effort`.
/// The list is the one the person's Codex keeps in ~/.codex/models_cache.json, read by the bridge.
enum CodexLaunch {
    typealias Choice = GrokLaunch.Choice

    struct Model: Equatable {
        var id: String
        var label: String
        var efforts: [String]
        var defaultEffort: String
    }

    /// Omits `--model`, so Codex uses its own default for the signed-in plan.
    static let defaultModel = "default"
    /// What the bridge read from Codex's model cache. Empty until it reports.
    static var discovered: [Model] = []

    static var models: [Choice] {
        [Choice(id: defaultModel, label: "Default")] + discovered.map { Choice(id: $0.id, label: $0.label) }
    }

    /// Every effort Codex knows, in order. Empty id omits the setting.
    static let allEfforts: [Choice] = [
        Choice(id: "", label: "Default"),
        Choice(id: "minimal", label: "Minimal"),
        Choice(id: "low", label: "Low"),
        Choice(id: "medium", label: "Medium"),
        Choice(id: "high", label: "High"),
        Choice(id: "xhigh", label: "Extra high"),
        Choice(id: "max", label: "Max"),
        Choice(id: "ultra", label: "Ultra"),
    ]

    /// Default plus what this model supports. A model the cache doesn't describe gets low to high.
    static func efforts(model: String) -> [Choice] {
        let supported = discovered.first { $0.id == model }?.efforts ?? ["low", "medium", "high"]
        return allEfforts.filter { $0.id.isEmpty || supported.contains($0.id) }
    }

    static func isWellFormed(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64
            && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" || $0 == ":" }
    }

    /// The bridge checks the id again before passing `--model`. A saved id survives a launch before the bridge reports.
    static func model(_ id: String) -> String? { isWellFormed(id) ? id : nil }

    static func effort(_ id: String) -> String? {
        allEfforts.contains(where: { $0.id == id }) ? id : nil
    }

    static func modelLabel(_ id: String) -> String {
        models.first { $0.id == id }?.label ?? (isWellFormed(id) && id != defaultModel ? id : "Default")
    }

    static func effortLabel(_ id: String) -> String {
        allEfforts.first { $0.id == id }?.label ?? "Default"
    }

    /// panel.json's `codex_models`: [{id, label, efforts, default}].
    static func parse(_ raw: Any?) -> [Model] {
        guard let list = raw as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        return list.compactMap { item in
            guard let id = item["id"] as? String, isWellFormed(id), id != defaultModel, seen.insert(id).inserted else { return nil }
            let efforts = (item["efforts"] as? [String] ?? []).filter { effort($0) != nil && !$0.isEmpty }
            let label = (item["label"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(40)) } ?? id
            return Model(id: id, label: label, efforts: efforts, defaultEffort: item["default"] as? String ?? "")
        }
    }
}

/// Models the column may pass to `cursor-agent --model`. Cursor has no separate reasoning setting:
/// thinking variants are their own model ids, so the picker shows no Reasoning row for it.
enum CursorLaunch {
    typealias Choice = GrokLaunch.Choice

    /// Omits `--model`, so Cursor uses the model chosen for the account.
    static let defaultModel = "default"
    /// What `cursor-agent models` listed on this Mac, from panel.json. Empty until the bridge has asked.
    static var discovered: [Choice] = []
    /// The picker shows this many of Cursor's models, plus the selected one, so the menu fits the window.
    static let menuLimit = 10

    static var models: [Choice] {
        [Choice(id: defaultModel, label: "Default")] + discovered
    }

    static func model(_ id: String) -> String? { CodexLaunch.isWellFormed(id) ? id : nil }

    static func modelLabel(_ id: String) -> String {
        models.first { $0.id == id }?.label ?? (CodexLaunch.isWellFormed(id) && id != defaultModel ? id : "Default")
    }

    /// panel.json's `cursor_models`: [{id, label}].
    static func parse(_ raw: Any?) -> [Choice] {
        guard let list = raw as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        return list.compactMap { item in
            guard let id = item["id"] as? String, CodexLaunch.isWellFormed(id), id != defaultModel,
                  seen.insert(id).inserted else { return nil }
            let label = (item["label"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(40)) } ?? id
            return Choice(id: id, label: label)
        }
    }
}

/// The cloud CLIs the column can run, with what Settings and the picker say about each.
enum AssistantCLI {
    struct Info {
        var id: String
        /// Settings, the picker cards, and permission sheets: "Codex".
        var name: String
        /// The column header: "Codex".
        var short: String
        /// "Cloud: OpenAI".
        var destination: String
        /// How to install it, shown when it isn't found.
        var install: String
    }

    static let all: [Info] = [
        Info(id: "grok", name: "Grok Build", short: "Grok", destination: "Cloud: xAI", install: "Install Grok Build from x.ai."),
        Info(id: "claude", name: "Claude Code", short: "Claude", destination: "Cloud: Anthropic",
             install: "Install Claude Code from claude.com/code."),
        Info(id: "codex", name: "Codex", short: "Codex", destination: "Cloud: OpenAI",
             install: "npm install -g @openai/codex, then codex login (ChatGPT)."),
        Info(id: "cursor", name: "Cursor CLI", short: "Cursor", destination: "Cloud: Cursor",
             install: "curl https://cursor.com/install -fsS | bash, then cursor-agent login."),
    ]

    static func info(_ id: String) -> Info? { all.first { $0.id == id } }
    static func isCLI(_ id: String) -> Bool { info(id) != nil }
}

/// Model and effort menus for whichever CLI the column is connected to.
/// Thinking for a local model, sent to Ollama as `reasoning_effort`. "none" turns thinking off.
/// Most models (Qwen, DeepSeek) only know on or off; gpt-oss also takes low, medium and high.
enum LocalLaunch {
    static let defaultEffort = "none"

    static func efforts(model: String) -> [GrokLaunch.Choice] {
        if model.lowercased().hasPrefix("gpt-oss") {
            return [.init(id: "low", label: "Low"), .init(id: "medium", label: "Medium"), .init(id: "high", label: "High")]
        }
        return [.init(id: "none", label: "Off"), .init(id: "medium", label: "On")]
    }

    /// The saved choice if this model offers it, otherwise its first (lightest) choice.
    static func effort(_ id: String, model: String) -> String {
        let choices = efforts(model: model)
        return choices.contains { $0.id == id } ? id : (choices.first?.id ?? defaultEffort)
    }

    static func effortLabel(_ id: String, model: String) -> String {
        efforts(model: model).first { $0.id == id }?.label ?? "Off"
    }
}

enum PanelLaunch {
    static func hasMenus(_ backend: String) -> Bool { AssistantCLI.isCLI(backend) }
    /// The picker's Reasoning row. Local models get one too, without the model menus. Cursor has none.
    static func hasEffort(_ backend: String) -> Bool {
        backend == "grok" || backend == "claude" || backend == "codex" || backend == "local"
    }

    static func models(_ backend: String) -> [GrokLaunch.Choice] {
        switch backend {
        case "claude": ClaudeLaunch.models
        case "codex": CodexLaunch.models
        case "cursor": CursorLaunch.models
        default: GrokLaunch.models
        }
    }

    /// `model` is the backend's current model: the local model's name, or Codex's model, whose efforts vary.
    static func efforts(_ backend: String, model: String = "") -> [GrokLaunch.Choice] {
        switch backend {
        case "local": LocalLaunch.efforts(model: model)
        case "claude": ClaudeLaunch.efforts
        case "codex": CodexLaunch.efforts(model: model)
        case "cursor": []
        default: GrokLaunch.efforts(model: model)
        }
    }

    static func modelLabel(_ backend: String, _ id: String) -> String {
        switch backend {
        case "claude": ClaudeLaunch.modelLabel(id)
        case "codex": CodexLaunch.modelLabel(id)
        case "cursor": CursorLaunch.modelLabel(id)
        default: GrokLaunch.modelLabel(id)
        }
    }

    static func effortLabel(_ backend: String, _ id: String, model: String = "") -> String {
        switch backend {
        case "local": LocalLaunch.effortLabel(id, model: model)
        case "claude": ClaudeLaunch.effortLabel(id)
        case "codex": CodexLaunch.effortLabel(id)
        case "cursor": "Default"
        default: GrokLaunch.effortLabel(id)
        }
    }

    /// "4.7 · Low" for the backend that ran the turn. Cursor has no effort, so its label is the model alone.
    /// Without a backend, Grok ids (all `grok-`) say which CLI ran it, and anything else reads as Claude.
    static func label(backend: String = "", model: String, effort: String) -> String {
        switch backend {
        case "codex": return "\(CodexLaunch.modelLabel(model)) · \(CodexLaunch.effortLabel(effort))"
        case "cursor": return CursorLaunch.modelLabel(model)
        case "claude": return "\(ClaudeLaunch.modelLabel(model)) · \(ClaudeLaunch.effortLabel(effort))"
        case "grok": return "\(GrokLaunch.modelLabel(model)) · \(GrokLaunch.effortLabel(effort))"
        default: break
        }
        if GrokLaunch.model(model) != nil {
            return "\(GrokLaunch.modelLabel(model)) · \(GrokLaunch.effortLabel(effort))"
        }
        return "\(ClaudeLaunch.modelLabel(model)) · \(ClaudeLaunch.effortLabel(effort))"
    }
}

struct PanelLinkStatus: Equatable {
    var hookMissing = false
    var grokPath = ""
    var claudePath = ""
    var codexPath = ""
    var cursorPath = ""
    var detail = ""
    var localOK = false
    var localDidCheck = false
    var localModels: [String] = []
    var localError = ""
    var localCheckedURL = ""
    var localCheckedKey = ""
    /// A probe is out. The model picker shows "Checking…" until it answers.
    var localProbing = false
    /// The server isn't answering, but Ollama is installed for this address, so Groyp Surfer can start it.
    var localStartable = false
    var localCheckedAt: Date?
    /// Which CLIs are signed in, from the bridge's last check. Nil until it has checked.
    var signedIn: [String: Bool]?

    /// Where the bridge found this CLI. Empty when it isn't installed.
    func path(_ backend: String) -> String {
        switch backend {
        case "grok": grokPath
        case "claude": claudePath
        case "codex": codexPath
        case "cursor": cursorPath
        default: ""
        }
    }
}

/// The column's floating menus. Held here so only one is open and automation can open them.
enum PanelMenu: Equatable {
    /// The add menu above the composer.
    case plus
    /// The model picker.
    case models
    /// Recent threads, from the header's ⋯.
    case sessions
    /// Tokens, context, speed, cost, and plan limits.
    case usage
}

/// The column task an agent tool call or turn change belongs to. A window can run several tasks at
/// once (TabStore+Tasks.swift); each session's calls run inside `withValue(session)`, so the
/// tab and permission state they read is that task's, even across awaits.
enum AgentScope {
    @TaskLocal static var session: AssistantSession?
}

/// Transcript and the localhost client for the assistant column. One per column task: the
/// column shows one, and the others keep running in the background (TabStore+Tasks.swift).
@MainActor
final class AssistantSession: ObservableObject {
    // MARK: This task's tabs (TabStore+AgentTabs.swift)

    /// Tabs the current turn opened, and which of them to keep when it ends.
    var agentTurnTabs: AgentTurnTabs?
    /// The tab this task works in during a turn. Tools without a tab act on it.
    var agentTabID: UUID?
    /// The tab it last read or acted on, kept running behind the page while off screen.
    var agentStageID: UUID?
    /// A background task finished and the person hasn't opened it yet.
    @Published var finishedUnseen = false
    /// The task's name in the column's task list: its first question.
    var taskTitle: String {
        let first = transcript.items.first { $0.role == .user }?.text ?? turnPrompt
        let line = first.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.isEmpty ? "New task" : String(line.prefix(80))
    }

    @Published var draft = ""
    /// Commands this task ran and files it made, newest last (AssistantUsage.swift).
    @Published var activity: [AssistantActivity] = []
    /// Images and files for the next message. Cleared when it is sent or the thread ends.
    @Published private(set) var attachments: [PanelAttachment] = []
    /// Why the last attachment was refused. Cleared by the next change.
    @Published var attachmentNotice = ""
    @Published var openMenu: PanelMenu?
    /// This window's CLI session. Empty starts a new conversation. Each window has its own, so two
    /// windows (or a private window and the one it came from) never write into one conversation.
    /// Kept in memory only, so quitting the app does not resume the last chat.
    @Published var sessionID = ""
    @Published var transcript = PanelTranscript()
    @Published private(set) var busy = false
    /// The turn the person let take control of the browser ("Allow for this task"). Reads and page
    /// actions in that turn don't ask again. It lapses when the turn ends or they take control back.
    @Published private(set) var controlTurn: String?

    var hasTaskControl: Bool { controlTurn != nil && controlTurn == activeTurn }

    func grantTaskControl() { controlTurn = activeTurn }

    /// "Take back control": later actions in this turn ask again. The turn keeps running.
    func revokeTaskControl() { controlTurn = nil }

    // MARK: Prompt injection

    /// The warning card while a turn waits on a page that tries to instruct the assistant.
    @Published private(set) var injectionAlert: InjectionAlert?
    private var injectionWaiter: CheckedContinuation<InjectionChoice, Never>?
    /// The turn that went on after a flagged page. Commands and files in it always ask.
    private(set) var flaggedTurn: String?
    var turnReadFlaggedPage: Bool { flaggedTurn != nil && flaggedTurn == activeTurn }
    /// Sites named only in hidden page text during this chat. Opening one always asks.
    private(set) var hiddenOnlyHosts: Set<String> = []

    /// How long the card waits. Nobody answering means Stop: the turn never goes on by itself.
    static var injectionWait: Duration = .seconds(600)

    /// Shows the card and waits for Continue, Stop, or Always ignore. Stop, a new chat, or the turn ending answers Stop.
    func askAboutInjection(_ alert: InjectionAlert) async -> InjectionChoice {
        resolveInjection(.stop)
        injectionAlert = alert
        let id = alert.id
        Task { [weak self] in
            try? await Task.sleep(for: Self.injectionWait)
            guard let self, self.injectionAlert?.id == id else { return }
            self.resolveInjection(.timedOut)
        }
        return await withCheckedContinuation { cont in injectionWaiter = cont }
    }

    func resolveInjection(_ choice: InjectionChoice) {
        injectionAlert = nil
        guard let waiter = injectionWaiter else { return }
        injectionWaiter = nil
        waiter.resume(returning: choice)
    }

    // MARK: Command cards (CommandApproval.swift)

    /// Commands the assistant asked to run in this chat, with what the person decided. Shown in the conversation.
    @Published var commandCards: [CommandApproval] = []
    var commandWaiters: [String: CheckedContinuation<CommandApproval.Decision, Never>] = [:]
    /// How long a card waits. Under the bridge's 130 s wait for the answer, so the model hears a denial.
    static var commandWait: Duration = .seconds(100)

    /// The person let a turn go on past a flagged page: from here on it asks before everything.
    func markFlaggedTurn(site: String = "") {
        if flaggedTurn != activeTurn { continuedSites = [] }
        flaggedTurn = activeTurn
        controlTurn = nil
        if !site.isEmpty { continuedSites.insert(site) }
    }

    /// Sites the person already continued past in this turn: reading them again doesn't ask twice.
    private var continuedSites: Set<String> = []
    func continuedPast(_ site: String) -> Bool { turnReadFlaggedPage && continuedSites.contains(site) }

    func noteHiddenOnlyHosts(_ hosts: Set<String>) { hiddenOnlyHosts.formUnion(hosts) }

    /// A flagged page goes out with the next message (shared tab, @tab): that turn counts as flagged.
    var flagNextTurn = false

    #if DEBUG
    /// Tests: a turn in progress without a bridge. Nil ends it, as Stop would.
    func setActiveTurnForTesting(_ id: String?, prompt: String = "", busy: Bool = false) {
        if id != nil {
            turnPrompt = prompt
            if busy { transcript.appendUser(prompt, turn: id!, model: "", effort: "") }
        }
        self.busy = id != nil && busy
        activeTurn = id
        if id == nil { controlTurn = nil }
    }
    #endif
    @Published private(set) var status = PanelLinkStatus()
    #if DEBUG
    func setStatusForTesting(_ change: (inout PanelLinkStatus) -> Void) { change(&status) }
    func receiveForTesting(_ object: [String: Any]) { receiveObject(object) }
    #endif
    @Published private(set) var composerFocusToken = 0
    /// The tab the person chose to share, as `tabID|host`. Empty means no page content goes out.
    /// Bound to one tab on one site, so switching tabs or sites never shares the new page silently.
    @Published private(set) var sharedTabKey = ""

    /// Search or Computer, for this window. Starts in Search; Computer lets the assistant create files and run commands.
    @Published var mode: AssistantMode = .search
    /// The mode the current CLI session was last told about. Nil until the first turn of a session.
    var briefedMode: AssistantMode?

    /// The tab and URL whose full brief the current CLI session already has. Cleared with the session.
    var briefedTabKey = ""
    /// The last selection sent, so an unchanged highlight is not resent each turn.
    var briefedSelection = ""

    private let settings: BrowserSettings
    private(set) var activeTurn: String? {
        didSet { if oldValue != activeTurn { onTurnChange?(oldValue, activeTurn) } }
    }
    /// Called when a turn starts (old nil) or ends (new nil). The window tracks the tabs a turn opens.
    var onTurnChange: ((_ ended: String?, _ started: String?) -> Void)?
    /// What the person asked in the current turn, as shown in the chat.
    private(set) var turnPrompt = ""
    private var probeID = ""
    private var probeStartedAt = Date.distantPast
    private var linkPort: Int?
    private var linkToken = ""
    private var panelWantsBridge = false
    private var settingsWantsBridge = false
    private var pageWantsBridge = false
    private var bridgeWatching = false
    private let statusWatch = DirectoryWatch()
    private let socket = PanelSocket()
    /// Runs a page tool inside the app. The bridge waits for the dictionary we send back.
    var performTool: ((String, [String: Any]) async -> [String: Any])?

    var bridgePort: Int? { linkPort }
    var bridgeToken: String { linkToken }

    /// Sends a request that isn't part of a turn (plan limits).
    func sendToBridge(_ message: [String: Any], port: Int) {
        var message = message
        message["token"] = linkToken
        socket.ensure(port: UInt16(port))
        socket.send(message)
    }

    /// A question Groyp Surfer answered itself, without a model turn (a "tell me when…" watch card).
    func addLocalExchange(_ question: String, reply: String) {
        let id = UUID().uuidString
        transcript.appendUser(question, turn: id)
        transcript.apply(.text(id: id, delta: reply))
        transcript.apply(.done(id: id, sessionID: ""))
    }

    /// Tab-watch checks waiting on the bridge's answer, by request id.
    private var judgeWaiters: [String: CheckedContinuation<[String: Any], Never>] = [:]

    /// Asks the bridge whether a watched page meets its condition (TabWatch.swift). No tools, no chat:
    /// the answer is `matched` (YES/NO), a short `note`, or an `error`.
    func judge(_ request: [String: Any]) async -> [String: Any] {
        refreshStatus()
        guard !status.hookMissing, let port = linkPort, !linkToken.isEmpty else {
            return ["error": status.hookMissing ? "Run scripts/install.sh once" : "The assistant bridge isn't running."]
        }
        let id = UUID().uuidString
        var message = request
        message["type"] = "judge"
        message["id"] = id
        message["token"] = linkToken
        return await withCheckedContinuation { continuation in
            judgeWaiters[id] = continuation
            socket.ensure(port: UInt16(port))
            socket.send(message)
            DispatchQueue.main.asyncAfter(deadline: .now() + 180) { [weak self] in
                self?.finishJudge(id, ["error": "The model took too long."])
            }
        }
    }

    private func finishJudge(_ id: String, _ answer: [String: Any]) {
        judgeWaiters.removeValue(forKey: id)?.resume(returning: answer)
    }

    init(settings: BrowserSettings) {
        self.settings = settings
        socket.onObject = { [weak self] object in self?.receiveObject(object) }
        socket.onClosed = { [weak self] in self?.bridgeClosed() }
    }

    /// Installed and signed in: the model picker lists only these. Before the bridge's first check,
    /// only the assistant already in use counts, so a signed-out CLI never flashes into the menu.
    func canUse(_ backend: String) -> Bool {
        guard AssistantCLI.isCLI(backend), !status.path(backend).isEmpty else { return false }
        return status.signedIn?[backend] ?? (backend == settings.assistantBackend)
    }

    /// Found on this Mac, but the bridge's check says it isn't signed in.
    func needsSignIn(_ backend: String) -> Bool {
        !status.path(backend).isEmpty && status.signedIn?[backend] == false
    }

    private var signInCheckedAt = Date.distantPast

    /// Asks the bridge to check sign-in again (the picker opened), at most every 10 seconds.
    func refreshSignIn() {
        guard Date().timeIntervalSince(signInCheckedAt) > 10 else { return }
        refreshStatus()
        guard !status.hookMissing, let port = linkPort, !linkToken.isEmpty else { return }
        signInCheckedAt = Date()
        socket.ensure(port: UInt16(port))
        socket.send(["type": "signin", "id": UUID().uuidString, "token": linkToken])
    }

    var connectedName: String {
        if settings.assistantBackend == "local" { return "Local" }
        return AssistantCLI.info(settings.assistantBackend)?.short ?? ""
    }

    /// Where messages go for the connected backend. Local is held to a loopback address by the bridge.
    var destination: (label: String, onDevice: Bool)? {
        if settings.assistantBackend == "local" { return ("On-device", true) }
        return AssistantCLI.info(settings.assistantBackend).map { ($0.destination, false) }
    }

    static func shareKey(for tab: BrowserTab) -> String? {
        guard !tab.isStartPage, let host = tab.displayURL?.host(), !host.isEmpty else { return nil }
        return "\(tab.id.uuidString)|\(host.lowercased())"
    }

    func isSharing(_ tab: BrowserTab) -> Bool {
        guard let key = Self.shareKey(for: tab) else { return false }
        return key == sharedTabKey
    }

    func shareTab(_ tab: BrowserTab) {
        guard let key = Self.shareKey(for: tab) else { return }
        sharedTabKey = key
    }

    func stopSharing() {
        sharedTabKey = ""
    }

    /// Check reached this address and key, and a model name is set.
    var localReady: Bool {
        let named = !settings.assistantLocalModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Ollama installed but not running still counts: the bridge starts it when a message is sent.
        return named && (localFound || localStartable)
    }

    /// Ollama is installed for the saved address but not running right now.
    var localStartable: Bool {
        localChecked && !status.localOK && status.localStartable
    }

    var localFound: Bool {
        localChecked && status.localOK
    }

    var localChecked: Bool {
        status.localDidCheck
            && status.localCheckedURL == settings.assistantLocalURL
            && status.localCheckedKey == settings.assistantLocalKey
    }

    var localBadge: String {
        if !localChecked { return "Not checked" }
        return localFound ? "Found" : "Not found"
    }

    /// Model names after a successful check, or the reason a check failed.
    var localStatusText: String {
        if localFound {
            if status.localModels.isEmpty { return "This Mac" }
            return status.localModels.prefix(3).joined(separator: ", ")
        }
        if localChecked {
            return status.localError.isEmpty ? "Not found" : status.localError
        }
        return "An OpenAI-compatible server on this Mac"
    }

    /// Puts a question in the composer and focuses it. Page content is added on Send, and only when shared.
    func placeDraft(_ text: String) {
        draft = text
        composerFocusToken += 1
    }

    /// Replaces the composer with a hand-typed question.
    func stageTyped(_ text: String) {
        draft = text
    }

    /// Adds what fits and notes the first thing that didn't.
    func attach(_ items: [PanelAttachment]) {
        var notice = ""
        for item in items {
            if attachments.count >= PanelAttachments.maxCount
                || (item.isImage && attachments.filter(\.isImage).count >= PanelAttachments.maxImages) {
                notice = PanelAttachmentError.full.localizedDescription
                break
            }
            attachments.append(item)
        }
        attachmentNotice = notice
    }

    func attach(urls: [URL]) {
        var loaded: [PanelAttachment] = []
        var failure = ""
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do { loaded.append(try PanelAttachments.load(url: url)) } catch {
                if failure.isEmpty { failure = error.localizedDescription }
            }
        }
        attach(loaded)
        if attachmentNotice.isEmpty { attachmentNotice = failure }
    }

    func removeAttachment(_ id: UUID) {
        attachments.removeAll { $0.id == id }
        attachmentNotice = ""
    }

    /// Text, or at least one attachment, and no turn running.
    var canSendDraft: Bool {
        !busy && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    func takeAttachments() -> [PanelAttachment] {
        let taken = attachments
        attachments = []
        attachmentNotice = ""
        return taken
    }

    func takeDraft() -> String {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        return text
    }

    /// A new chat starts with nothing shared and nothing briefed.
    private func resetSharing() {
        sharedTabKey = ""
        briefedTabKey = ""
        briefedMode = nil
        briefedSelection = ""
    }

    func connect(_ backend: String) {
        if backend == "local" {
            guard localReady else { return }
        } else {
            guard AssistantCLI.isCLI(backend), !status.path(backend).isEmpty else { return }
        }
        if settings.assistantBackend != backend {
            sessionID = ""
            transcript = PanelTranscript()
            activeTurn = nil
            controlTurn = nil
            busy = false
            resetSharing()
        }
        settings.assistantBackend = backend
    }

    func newChat() {
        endConversation(keepDraft: false)
    }

    /// The model picker lists every backend's models. Picking one on another backend switches to it.
    func choose(backend: String, model: String) {
        if backend == "local" {
            chooseLocal(model)
            return
        }
        if settings.assistantBackend != backend {
            connect(backend)
            guard settings.assistantBackend == backend else { return }
        }
        setModel(model, backend: backend)
    }

    /// Picks one of the models the local server lists. A different model ends the current chat; the draft stays.
    private func chooseLocal(_ model: String) {
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != settings.assistantLocalModel else {
            connect("local")
            return
        }
        let wasLocal = settings.assistantBackend == "local"
        settings.assistantLocalModel = name
        if wasLocal {
            if !sessionID.isEmpty || !transcript.items.isEmpty || activeTurn != nil {
                endConversation(keepDraft: true)
            }
        } else {
            connect("local")
        }
    }

    /// What the model picker says about the local server when it can't offer a model.
    var localMenuState: (badge: String, hint: String) {
        if status.localProbing && !localChecked { return ("Checking…", "Looking for Ollama on this Mac…") }
        if !localChecked { return ("On-device", "Looking for Ollama on this Mac…") }
        if !status.localOK && status.localStartable {
            return ("Not running", "Ollama isn't running. Start it here, or pick a model and send: Groyp Surfer starts it.")
        }
        if !status.localOK {
            let usesDefault = settings.assistantLocalURL == BrowserSettings.defaultLocalEndpoint
            return ("Not running", usesDefault
                    ? "Ollama isn't running. Open Ollama, then reopen this menu."
                    : (status.localError.isEmpty ? "The local server isn't answering." : status.localError))
        }
        if status.localModels.isEmpty {
            return ("No models", "No models installed. Run ollama pull qwen3.5:2b, then reopen this menu.")
        }
        return ("On-device", "")
    }

    /// Checks the local server again when the picker opens, at most every few seconds.
    func refreshLocal() {
        if status.localProbing, Date().timeIntervalSince(probeStartedAt) < 8 { return }
        if localChecked, let at = status.localCheckedAt, Date().timeIntervalSince(at) < 4 { return }
        checkLocal()
    }

    /// Picks a Grok Build model. A different model ends the current chat. The composer draft stays.
    func setGrokModel(_ id: String) {
        guard let model = GrokLaunch.model(id), model != settings.assistantGrokModel else { return }
        settings.assistantGrokModel = model
        if !GrokLaunch.efforts(model: model).contains(where: { $0.id == settings.assistantGrokEffort }) {
            settings.assistantGrokEffort = ""
        }
        if !sessionID.isEmpty || !transcript.items.isEmpty || activeTurn != nil {
            endConversation(keepDraft: true)
        }
    }

    /// Picks the reasoning effort for the next Grok turn. The current chat stays.
    func setGrokEffort(_ id: String) {
        guard let effort = GrokLaunch.effort(id) else { return }
        settings.assistantGrokEffort = effort
    }

    /// Picks a Claude model for the next turn. Claude Code resumes a session on any model, so the chat stays.
    func setClaudeModel(_ id: String) {
        guard let model = ClaudeLaunch.model(id) else { return }
        settings.assistantClaudeModel = model
    }

    /// Picks the effort for the next Claude turn. The current chat stays.
    func setClaudeEffort(_ id: String) {
        guard let effort = ClaudeLaunch.effort(id) else { return }
        settings.assistantClaudeEffort = effort
    }

    /// Picks a Codex model for the next turn. `codex exec resume` takes any model, so the chat stays.
    /// An effort the new model doesn't offer goes back to Default.
    func setCodexModel(_ id: String) {
        guard let model = CodexLaunch.model(id) else { return }
        settings.assistantCodexModel = model
        if !CodexLaunch.efforts(model: model).contains(where: { $0.id == settings.assistantCodexEffort }) {
            settings.assistantCodexEffort = ""
        }
    }

    func setCodexEffort(_ id: String) {
        guard let effort = CodexLaunch.effort(id) else { return }
        settings.assistantCodexEffort = effort
    }

    /// Picks a Cursor model for the next turn. `--resume` takes any model, so the chat stays.
    func setCursorModel(_ id: String) {
        guard let model = CursorLaunch.model(id) else { return }
        settings.assistantCursorModel = model
    }

    /// Model chosen for the connected CLI. Grok's value for any other backend.
    var launchModel: String {
        switch settings.assistantBackend {
        case "claude": settings.assistantClaudeModel
        case "codex": settings.assistantCodexModel
        case "cursor": settings.assistantCursorModel
        default: settings.assistantGrokModel
        }
    }

    /// Effort chosen for the connected CLI. Grok's value for any other backend.
    var launchEffort: String {
        switch settings.assistantBackend {
        case "claude": settings.assistantClaudeEffort
        case "codex": settings.assistantCodexEffort
        case "cursor": ""
        case "local": localEffort
        default: grokEffort
        }
    }

    /// The saved Grok effort if the chosen model takes it; otherwise Default (the model's own).
    var grokEffort: String {
        let saved = settings.assistantGrokEffort
        return GrokLaunch.efforts(model: settings.assistantGrokModel).contains { $0.id == saved } ? saved : ""
    }

    /// The model whose efforts the Reasoning row lists: the local model's name, or the CLI's model.
    var effortModel: String {
        settings.assistantBackend == "local" ? settings.assistantLocalModel : launchModel
    }

    /// Thinking for the selected local model, held to what that model offers.
    var localEffort: String {
        LocalLaunch.effort(settings.assistantLocalEffort, model: settings.assistantLocalModel)
    }

    func setModel(_ id: String) {
        setModel(id, backend: settings.assistantBackend)
    }

    private func setModel(_ id: String, backend: String) {
        switch backend {
        case "claude": setClaudeModel(id)
        case "codex": setCodexModel(id)
        case "cursor": setCursorModel(id)
        case "grok": setGrokModel(id)
        default: break
        }
    }

    /// The effort saved for any backend, held to what its current model takes.
    func effort(for backend: String) -> String {
        switch backend {
        case "claude": settings.assistantClaudeEffort
        case "codex": settings.assistantCodexEffort
        case "cursor": ""
        case "local": localEffort
        default: grokEffort
        }
    }

    /// The model whose efforts a backend's Reasoning menu lists.
    func effortModel(for backend: String) -> String {
        switch backend {
        case "local": settings.assistantLocalModel
        case "claude": settings.assistantClaudeModel
        case "codex": settings.assistantCodexModel
        case "cursor": settings.assistantCursorModel
        default: settings.assistantGrokModel
        }
    }

    /// Each CLI keeps its own effort, so picking one in the menu doesn't switch assistants.
    func setEffort(_ id: String, backend: String) {
        switch backend {
        case "local": settings.assistantLocalEffort = id
        case "claude": setClaudeEffort(id)
        case "codex": setCodexEffort(id)
        case "cursor": break
        default: setGrokEffort(id)
        }
    }

    func setEffort(_ id: String) {
        switch settings.assistantBackend {
        case "local": settings.assistantLocalEffort = id
        case "claude": setClaudeEffort(id)
        case "codex": setCodexEffort(id)
        case "cursor": break
        default: setGrokEffort(id)
        }
    }

    /// The question to send again, after the model and effort are applied.
    /// A Grok model other than the one that owns the CLI session drops that session. The transcript stays.
    /// Claude keeps its session on any model.
    func prepareRerun(turnID: String, model: String, effort: String) -> (text: String, verbatim: Bool)? {
        guard !busy else { return nil }
        guard let user = transcript.turns().first(where: { $0.id == turnID })?.user else { return nil }
        if settings.assistantBackend == "local" { return (user.text, user.verbatim) }
        if settings.assistantBackend == "claude" {
            settings.assistantClaudeModel = ClaudeLaunch.model(model) ?? settings.assistantClaudeModel
            settings.assistantClaudeEffort = ClaudeLaunch.effort(effort) ?? settings.assistantClaudeEffort
            return (user.text, user.verbatim)
        }
        // Codex and Cursor resume a session on any model.
        if settings.assistantBackend == "codex" {
            setCodexModel(model)
            setCodexEffort(effort)
            return (user.text, user.verbatim)
        }
        if settings.assistantBackend == "cursor" {
            setCursorModel(model)
            return (user.text, user.verbatim)
        }
        let nextModel = GrokLaunch.model(model) ?? settings.assistantGrokModel
        let nextEffort = GrokLaunch.effort(effort) ?? settings.assistantGrokEffort
        if settings.assistantBackend == "grok" && nextModel != sessionModel {
            sessionID = ""
        }
        settings.assistantGrokModel = nextModel
        settings.assistantGrokEffort = nextEffort
        return (user.text, user.verbatim)
    }

    /// Replaces the open transcript with a saved chat and resumes its CLI session on the next send.
    func openChat(_ id: String) {
        guard let chat = settings.assistantChats.first(where: { $0.id == id }) else { return }
        if chat.id == openArchiveID && !transcript.items.isEmpty { return }
        archiveTranscript()
        if let turn = activeTurn {
            socket.send(stopMessage(turn))
        }
        activeTurn = nil
        controlTurn = nil
        resolveInjection(.stop)
        hiddenOnlyHosts = []
        busy = false
        settings.assistantBackend = chat.backend
        if chat.backend == "grok" {
            if let model = GrokLaunch.model(chat.model) { settings.assistantGrokModel = model }
            if let effort = GrokLaunch.effort(chat.effort) { settings.assistantGrokEffort = effort }
        } else if chat.backend == "claude" {
            if let model = ClaudeLaunch.model(chat.model) { settings.assistantClaudeModel = model }
            if let effort = ClaudeLaunch.effort(chat.effort) { settings.assistantClaudeEffort = effort }
        } else if chat.backend == "codex" {
            if let model = CodexLaunch.model(chat.model) { settings.assistantCodexModel = model }
            if let effort = CodexLaunch.effort(chat.effort) { settings.assistantCodexEffort = effort }
        } else if chat.backend == "cursor" {
            if let model = CursorLaunch.model(chat.model) { settings.assistantCursorModel = model }
        }
        sessionID = chat.sessionID
        transcript = PanelTranscript.restored(from: chat)
        skipPendingCommands()
        activity = []
        commandCards = []
        draft = ""
        attachments = []
        attachmentNotice = ""
        resetSharing()
    }

    private var sessionModel: String {
        transcript.turns().last(where: { !($0.user?.model ?? "").isEmpty })?.user?.model ?? ""
    }

    private var openArchiveID: String {
        let session = sessionID.isEmpty ? transcript.sessionID : sessionID
        return session.isEmpty ? transcript.archiveID : session
    }

    private func archiveTranscript() {
        if sessionID.isEmpty && transcript.sessionID.isEmpty && transcript.archiveID.isEmpty
            && transcript.turns().contains(where: { !$0.responseText.isEmpty }) {
            transcript.archiveID = UUID().uuidString
        }
        let session = sessionID.isEmpty ? transcript.sessionID : sessionID
        guard let chat = AssistantChat.capture(
            backend: settings.assistantBackend,
            sessionID: session,
            model: launchModel,
            effort: launchEffort,
            transcript: transcript
        ) else { return }
        settings.rememberChat(chat)
    }

    private func endConversation(keepDraft: Bool) {
        archiveTranscript()
        if let id = activeTurn {
            socket.send(stopMessage(id))
        }
        activeTurn = nil
        controlTurn = nil
        resolveInjection(.stop)
        skipPendingCommands()
        hiddenOnlyHosts = []
        busy = false
        transcript = PanelTranscript()
        activity = []
        commandCards = []
        sessionID = ""
        briefedTabKey = ""
        briefedMode = nil
        briefedSelection = ""
        if !keepDraft {
            draft = ""
            attachments = []
            attachmentNotice = ""
            sharedTabKey = ""
        }
    }

    func stop() {
        resolveInjection(.stop)
        skipPendingCommands()
        guard let id = activeTurn else { return }
        socket.send(stopMessage(id))
        // The bridge answers a stop with "done". If it can't (it's stuck or gone), Stop still ends the turn here,
        // so the timer never keeps running after a click. Anything the bridge sends later for this turn is ignored.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, self.activeTurn == id else { return }
            self.receive(.done(id: id, sessionID: ""))
        }
    }

    func beginTurn(display: String, outbound: String, verbatim: Bool = false, images: [String] = [],
                   attachmentNames: [String] = [], thumbnails: [PanelTranscript.SentImage] = []) {
        let backend = settings.assistantBackend
        guard AssistantCLI.isCLI(backend) || backend == "local" else { return }
        let id = UUID().uuidString
        let model = PanelLaunch.hasMenus(backend) ? launchModel : ""
        let effort = PanelLaunch.hasMenus(backend) ? launchEffort : ""
        if backend == "grok", !sessionModel.isEmpty, sessionModel != model {
            sessionID = ""
        }
        transcript.appendUser(display, turn: id, model: model, effort: effort, verbatim: verbatim,
                              attachments: attachmentNames, thumbnails: thumbnails)
        busy = true
        turnPrompt = display
        activeTurn = id
        if flagNextTurn {
            flaggedTurn = id
            flagNextTurn = false
        }
        refreshStatus()
        guard !status.hookMissing, let port = linkPort, !linkToken.isEmpty else {
            fail(id, status.hookMissing
                 ? "Run scripts/install.sh once, then update from source"
                 : "The assistant bridge isn't running.")
            return
        }
        var message: [String: Any] = [
            "type": "turn", "id": id, "backend": backend,
            "session": sessionID, "text": outbound, "token": linkToken,
            // What the person typed, without the first-message note (the bridge's watch nudge reads it).
            "asked": display,
        ]
        if backend == "grok" {
            message["model"] = settings.assistantGrokModel
            message["effort"] = grokEffort
        } else if backend == "claude" {
            message["model"] = settings.assistantClaudeModel
            message["effort"] = settings.assistantClaudeEffort
        } else if backend == "codex" {
            message["model"] = settings.assistantCodexModel
            message["effort"] = settings.assistantCodexEffort
        } else if backend == "cursor" {
            message["model"] = settings.assistantCursorModel
        } else if backend == "local" {
            message["endpoint"] = settings.assistantLocalURL
            message["model"] = settings.assistantLocalModel.trimmingCharacters(in: .whitespacesAndNewlines)
            message["key"] = settings.assistantLocalKey
            message["unload"] = settings.assistantLocalUnload
            message["effort"] = localEffort
        }
        if !images.isEmpty {
            message["images"] = images
        }
        socket.ensure(port: UInt16(port))
        socket.send(["type": "attach", "id": id, "token": linkToken])
        socket.send(message)
    }

    /// The assistant column is on screen. Starts the bridge if nobody else is already watching it.
    func setPanelWatch(_ on: Bool) {
        panelWantsBridge = on
        updateBridgeWatch()
    }

    /// Settings is showing the assistant paths. Same bridge, stopped when that page closes.
    func setSettingsWatch(_ on: Bool) {
        settingsWantsBridge = on
        updateBridgeWatch()
    }

    /// The full-width assistant tab is showing this task.
    func setPageWatch(_ on: Bool) {
        pageWantsBridge = on
        updateBridgeWatch()
    }

    /// Starts the application-scripts hook and reads panel.json. Quiet under tests.
    func startBridge() { setPanelWatch(true) }

    /// Asks the bridge whether the saved local address lists models.
    func checkLocal() {
        refreshStatus()
        let endpoint = settings.assistantLocalURL
        let key = settings.assistantLocalKey
        guard !status.hookMissing, let port = linkPort, !linkToken.isEmpty else {
            status.localDidCheck = true
            status.localOK = false
            status.localModels = []
            status.localCheckedURL = endpoint
            status.localCheckedKey = key
            status.localCheckedAt = Date()
            status.localProbing = false
            status.localError = status.hookMissing
                ? "Run scripts/install.sh once, then update from source"
                : "The assistant bridge isn't running."
            return
        }
        let id = UUID().uuidString
        probeID = id
        probeStartedAt = Date()
        status.localProbing = true
        status.localError = ""
        socket.ensure(port: UInt16(port))
        socket.send([
            "type": "probe", "id": id, "token": linkToken,
            "endpoint": endpoint, "key": key,
        ])
        // A stale panel.json (the bridge is restarting) means nobody answers. Don't say "Checking…" forever.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard let self, self.probeID == id else { return }
            self.probeID = ""
            self.status.localProbing = false
            self.status.localDidCheck = true
            self.status.localOK = false
            self.status.localModels = []
            self.status.localCheckedURL = endpoint
            self.status.localCheckedKey = key
            self.status.localCheckedAt = Date()
            self.status.localError = "The assistant bridge didn't answer. Try again in a moment."
        }
    }

    /// Opens Ollama in the background and checks it again once it answers (up to about 30 s).
    func startLocal() {
        refreshStatus()
        guard !status.hookMissing, let port = linkPort, !linkToken.isEmpty else { return }
        let id = UUID().uuidString
        probeID = id
        probeStartedAt = Date().addingTimeInterval(40)
        status.localProbing = true
        status.localDidCheck = false
        status.localError = ""
        socket.ensure(port: UInt16(port))
        socket.send([
            "type": "start_local", "id": id, "token": linkToken,
            "endpoint": settings.assistantLocalURL, "key": settings.assistantLocalKey,
        ])
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(45))
            guard let self, self.probeID == id else { return }
            self.probeID = ""
            self.status.localProbing = false
            self.status.localDidCheck = true
            self.status.localOK = false
            self.status.localCheckedURL = self.settings.assistantLocalURL
            self.status.localCheckedKey = self.settings.assistantLocalKey
            self.status.localCheckedAt = Date()
            self.status.localError = "Ollama didn't start in time."
        }
    }

    private func updateBridgeWatch() {
        let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.arguments.contains("-NGAutomation")
        if testing {
            refreshStatus()
            return
        }
        let want = panelWantsBridge || settingsWantsBridge || pageWantsBridge
        guard want != bridgeWatching else { return }
        bridgeWatching = want
        if want {
            launchHook()
            refreshStatus()
            let directory = AgentServer.statusFile.deletingLastPathComponent()
            statusWatch.start(directory: directory) { [weak self] in self?.refreshStatus() }
        } else {
            statusWatch.stop()
        }
    }

    private func launchHook() {
        guard let hook = try? FileManager.default
            .url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("start-panel-bridge"),
              FileManager.default.isExecutableFile(atPath: hook.path),
              let task = try? NSUserUnixTask(url: hook) else {
            status.hookMissing = true
            status.detail = "Run scripts/install.sh once, then update from source"
            return
        }
        status.hookMissing = false
        if status.detail.isEmpty { status.detail = "Starting the assistant…" }
        task.execute(withArguments: []) { _ in }
    }

    private func refreshStatus() {
        let file = AgentServer.statusFile.deletingLastPathComponent().appendingPathComponent("panel.json")
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            if status.hookMissing || !FileManager.default.isExecutableFile(atPath: hookPath) {
                status.hookMissing = true
                status.detail = "Run scripts/install.sh once, then update from source"
            }
            return
        }
        status.hookMissing = false
        status.grokPath = json["grok"] as? String ?? ""
        status.claudePath = json["claude"] as? String ?? ""
        status.codexPath = json["codex"] as? String ?? ""
        status.cursorPath = json["cursor"] as? String ?? ""
        if let signed = json["signed_in"] as? [String: Bool] { status.signedIn = signed }
        let grokEfforts = GrokLaunch.parseEfforts(json["grok_efforts"])
        if !grokEfforts.isEmpty, grokEfforts != GrokLaunch.discoveredEfforts {
            GrokLaunch.discoveredEfforts = grokEfforts
            objectWillChange.send()
        }
        status.detail = ""
        let newPort = json["port"] as? Int
        let newToken = json["token"] as? String ?? ""
        let relinked = newPort != linkPort || newToken != linkToken
        linkPort = newPort
        linkToken = newToken
        // The bridge just (re)started: a local check that went to the old one gets sent again.
        if relinked, status.localProbing || (status.localDidCheck && !status.localOK) {
            DispatchQueue.main.async { [weak self] in self?.checkLocal() }
        }
        let listed = GrokLaunch.choices(fromIDs: json["grok_models"] as? [String] ?? [])
        if !listed.isEmpty, listed != GrokLaunch.discovered {
            GrokLaunch.discovered = listed
            objectWillChange.send()
        }
        let codex = CodexLaunch.parse(json["codex_models"])
        if !codex.isEmpty, codex != CodexLaunch.discovered {
            CodexLaunch.discovered = codex
            objectWillChange.send()
        }
        let cursor = CursorLaunch.parse(json["cursor_models"])
        if !cursor.isEmpty, cursor != CursorLaunch.discovered {
            CursorLaunch.discovered = cursor
            objectWillChange.send()
        }
    }

    private var hookPath: String {
        (try? FileManager.default
            .url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("start-panel-bridge").path) ?? ""
    }

    private func receiveObject(_ object: [String: Any]) {
        switch object["type"] as? String {
        case "signin":
            if let signed = object["signed_in"] as? [String: Bool] { status.signedIn = signed }
            return
        case "limits":
            AssistantPlanUsage.shared.record(object)
            return
        case "judge":
            if let id = object["id"] as? String { finishJudge(id, object) }
            return
        case "usage":
            guard let id = object["id"] as? String, id == activeTurn else { return }
            transcript.recordUsage(PanelUsage(object), turn: id)
            return
        case "command", "command_output":
            recordCommand(object)
            return
        default:
            break
        }
        if (object["type"] as? String) == "probe" {
            guard (object["id"] as? String) == probeID else { return }
            guard (object["endpoint"] as? String) == settings.assistantLocalURL else { return }
            status.localDidCheck = true
            status.localOK = object["ok"] as? Bool ?? false
            status.localModels = object["models"] as? [String] ?? []
            status.localStartable = object["startable"] as? Bool ?? false
            // Nothing typed yet: take the first installed model, so Connect works right away.
            if status.localOK, let first = status.localModels.first,
               settings.assistantLocalModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                settings.assistantLocalModel = first
            }
            status.localError = object["error"] as? String ?? ""
            status.localCheckedURL = settings.assistantLocalURL
            status.localCheckedKey = settings.assistantLocalKey
            status.localCheckedAt = Date()
            status.localProbing = false
            probeID = ""
            return
        }
        if let call = PanelBridge.toolCall(in: object) {
            let token = linkToken
            Task {
                let result = await self.performTool?(call.name, call.arguments)
                    ?? ["ok": false, "error": "Browser window is gone"]
                self.socket.send(PanelBridge.toolResult(id: call.id, token: token, result: result))
            }
            return
        }
        if let event = PanelBridgeEvent.parse(object) { receive(event) }
    }

    private func receive(_ event: PanelBridgeEvent) {
        guard event.id == activeTurn else { return }
        transcript.apply(event)
        switch event {
        case .done(_, let session):
            if !session.isEmpty {
                sessionID = session
                transcript.sessionID = session
            }
            busy = false
            activeTurn = nil
            controlTurn = nil
            if injectionAlert?.duringTurn == true { resolveInjection(.stop) }
            skipPendingCommands()
            archiveTranscript()
        case .error:
            busy = false
            activeTurn = nil
            controlTurn = nil
            if injectionAlert?.duringTurn == true { resolveInjection(.stop) }
            skipPendingCommands()
            archiveTranscript()
        default:
            break
        }
    }

    private func bridgeClosed() {
        for id in Array(judgeWaiters.keys) { finishJudge(id, ["error": "The assistant bridge isn't running."]) }
        guard let id = activeTurn else { return }
        fail(id, "The assistant bridge isn't running.")
    }

    private func fail(_ id: String, _ text: String) {
        transcript.apply(.error(id: id, text: text))
        busy = false
        activeTurn = nil
        controlTurn = nil
    }

    private func stopMessage(_ id: String) -> [String: Any] {
        ["type": "stop", "id": id, "token": linkToken]
    }
}

/// One TCP connection to the panel bridge. Newline-delimited JSON.
@MainActor
private final class PanelSocket {
    var onObject: (([String: Any]) -> Void)?
    var onClosed: (() -> Void)?

    private var connection: NWConnection?
    private var port: UInt16?
    private var buffer = Data()
    private var ready = false
    private var queued: [Data] = []
    private var generation = 0

    func ensure(port: UInt16) {
        if self.port == port, connection != nil { return }
        generation += 1
        let generation = generation
        connection?.cancel()
        ready = false
        buffer.removeAll()
        self.port = port
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let connection = NWConnection(host: "127.0.0.1", port: nwPort, using: .tcp)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                switch state {
                case .ready:
                    self.ready = true
                    let waiting = self.queued
                    self.queued = []
                    for data in waiting {
                        connection.send(content: data, completion: .contentProcessed { _ in })
                    }
                case .failed, .waiting:
                    // .waiting is what a refused port looks like; NWConnection would retry forever.
                    self.drop()
                default:
                    break
                }
            }
        }
        connection.start(queue: .main)
        receive(connection, generation: generation)
    }

    /// Forgets a dead connection so the next `ensure` dials again, and fails what was queued.
    private func drop() {
        generation += 1
        connection?.cancel()
        connection = nil
        port = nil
        ready = false
        buffer.removeAll()
        queued.removeAll()
        onClosed?()
    }

    func send(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(0x0A)
        if ready, let connection {
            connection.send(content: data, completion: .contentProcessed { _ in })
        } else {
            queued.append(data)
        }
    }

    private func receive(_ connection: NWConnection, generation: Int) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, complete, _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                if let data { self.buffer.append(data) }
                while let range = self.buffer.range(of: Data([0x0A])) {
                    let line = self.buffer.subdata(in: self.buffer.startIndex..<range.lowerBound)
                    self.buffer.removeSubrange(self.buffer.startIndex..<range.upperBound)
                    guard !line.isEmpty,
                          let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                    self.onObject?(object)
                }
                if complete {
                    self.drop()
                } else {
                    self.receive(connection, generation: generation)
                }
            }
        }
    }
}
