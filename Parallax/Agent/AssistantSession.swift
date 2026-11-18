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

        /// "4.7 · Low" or "Opus · High" when this question recorded a Grok or Claude model.
        var launchLabel: String? {
            guard let model = user?.model, !model.isEmpty else { return nil }
            return PanelLaunch.label(model: model, effort: user?.effort ?? "")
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
            if let index = items.lastIndex(where: { $0.turnID == id && $0.role == .assistant && $0.open }) {
                items[index].text += delta
            } else {
                assistantCount += 1
                items.append(Item(id: "\(id)-a-\(assistantCount)", role: .assistant, text: delta, turnID: id, open: true))
            }
        case .thought(let id, let delta):
            guard !delta.isEmpty else { return }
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
        guard backend == "grok" || backend == "claude" || backend == "local" else { return nil }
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
    /// Empty id omits the flag and keeps the model's own effort.
    static let efforts: [Choice] = [
        Choice(id: "", label: "Default"),
        Choice(id: "minimal", label: "Minimal"),
        Choice(id: "low", label: "Low"),
        Choice(id: "medium", label: "Medium"),
        Choice(id: "xhigh", label: "Extra high"),
        Choice(id: "max", label: "Max"),
    ]

    /// A known id, or one the installed CLI listed. A saved id survives a launch before the bridge reports.
    static func model(_ id: String) -> String? {
        if builtIn.contains(where: { $0.id == id }) || discovered.contains(where: { $0.id == id }) { return id }
        return nil
    }

    static func effort(_ id: String) -> String? {
        efforts.contains(where: { $0.id == id }) ? id : nil
    }

    static func modelLabel(_ id: String) -> String {
        models.first { $0.id == id }?.label ?? builtIn.first { $0.id == id }?.label
            ?? (isWellFormed(id) ? String(id.dropFirst("grok-".count)) : "4.7")
    }

    static func effortLabel(_ id: String) -> String {
        efforts.first { $0.id == id }?.label ?? "Default"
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
    static func hasMenus(_ backend: String) -> Bool { backend == "grok" || backend == "claude" }
    /// The picker's Reasoning row. Local models get one too, without the model menus.
    static func hasEffort(_ backend: String) -> Bool { hasMenus(backend) || backend == "local" }

    static func models(_ backend: String) -> [GrokLaunch.Choice] {
        backend == "claude" ? ClaudeLaunch.models : GrokLaunch.models
    }

    static func efforts(_ backend: String, localModel: String = "") -> [GrokLaunch.Choice] {
        if backend == "local" { return LocalLaunch.efforts(model: localModel) }
        return backend == "claude" ? ClaudeLaunch.efforts : GrokLaunch.efforts
    }

    static func modelLabel(_ backend: String, _ id: String) -> String {
        backend == "claude" ? ClaudeLaunch.modelLabel(id) : GrokLaunch.modelLabel(id)
    }

    static func effortLabel(_ backend: String, _ id: String, localModel: String = "") -> String {
        if backend == "local" { return LocalLaunch.effortLabel(id, model: localModel) }
        return backend == "claude" ? ClaudeLaunch.effortLabel(id) : GrokLaunch.effortLabel(id)
    }

    /// Grok ids all start with `grok-`, so a recorded model says which CLI ran it.
    static func label(model: String, effort: String) -> String {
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
    var detail = ""
    var localOK = false
    var localDidCheck = false
    var localModels: [String] = []
    var localError = ""
    var localCheckedURL = ""
    var localCheckedKey = ""
    /// A probe is out. The model picker shows "Checking…" until it answers.
    var localProbing = false
    /// The server isn't answering, but Ollama is installed for this address, so Parallax can start it.
    var localStartable = false
    var localCheckedAt: Date?
}

/// The column's floating menus. Held here so only one is open and automation can open them.
enum PanelMenu: Equatable {
    /// The add menu above the composer.
    case plus
    /// The model picker.
    case models
    /// Recent threads, from the header's ⋯.
    case sessions
}

/// Transcript and the localhost client for the assistant column.
@MainActor
final class AssistantSession: ObservableObject {
    @Published var draft = ""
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

    #if DEBUG
    /// Tests: a turn in progress without a bridge. Nil ends it, as Stop would.
    func setActiveTurnForTesting(_ id: String?) {
        activeTurn = id
        if id == nil { controlTurn = nil }
    }
    #endif
    @Published private(set) var status = PanelLinkStatus()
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
    private(set) var activeTurn: String?
    private var probeID = ""
    private var probeStartedAt = Date.distantPast
    private var linkPort: Int?
    private var linkToken = ""
    private var panelWantsBridge = false
    private var settingsWantsBridge = false
    private var bridgeWatching = false
    private let statusWatch = DirectoryWatch()
    private let socket = PanelSocket()
    /// Runs a page tool inside the app. The bridge waits for the dictionary we send back.
    var performTool: ((String, [String: Any]) async -> [String: Any])?

    init(settings: BrowserSettings) {
        self.settings = settings
        socket.onObject = { [weak self] object in self?.receiveObject(object) }
        socket.onClosed = { [weak self] in self?.bridgeClosed() }
    }

    var connectedName: String {
        switch settings.assistantBackend {
        case "grok": "Grok"
        case "claude": "Claude"
        case "local": "Local"
        default: ""
        }
    }

    /// Where messages go for the connected backend. Local is held to a loopback address by the bridge.
    var destination: (label: String, onDevice: Bool)? {
        switch settings.assistantBackend {
        case "grok": ("Cloud: xAI", false)
        case "claude": ("Cloud: Anthropic", false)
        case "local": ("On-device", true)
        default: nil
        }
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
        switch backend {
        case "grok":
            guard !status.grokPath.isEmpty else { return }
        case "claude":
            guard !status.claudePath.isEmpty else { return }
        case "local":
            guard localReady else { return }
        default:
            return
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
        if backend == "claude" { setClaudeModel(model) } else if backend == "grok" { setGrokModel(model) }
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
            return ("Not running", "Ollama isn't running. Start it here, or pick a model and send: Parallax starts it.")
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

    /// Model chosen for the connected CLI. Grok's value for any other backend.
    var launchModel: String {
        settings.assistantBackend == "claude" ? settings.assistantClaudeModel : settings.assistantGrokModel
    }

    /// Effort chosen for the connected CLI. Grok's value for any other backend.
    var launchEffort: String {
        switch settings.assistantBackend {
        case "claude": settings.assistantClaudeEffort
        case "local": localEffort
        default: settings.assistantGrokEffort
        }
    }

    /// Thinking for the selected local model, held to what that model offers.
    var localEffort: String {
        LocalLaunch.effort(settings.assistantLocalEffort, model: settings.assistantLocalModel)
    }

    func setModel(_ id: String) {
        if settings.assistantBackend == "claude" { setClaudeModel(id) } else { setGrokModel(id) }
    }

    func setEffort(_ id: String) {
        if settings.assistantBackend == "local" {
            settings.assistantLocalEffort = id
            return
        }
        if settings.assistantBackend == "claude" { setClaudeEffort(id) } else { setGrokEffort(id) }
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
        busy = false
        settings.assistantBackend = chat.backend
        if chat.backend == "grok" {
            if let model = GrokLaunch.model(chat.model) { settings.assistantGrokModel = model }
            if let effort = GrokLaunch.effort(chat.effort) { settings.assistantGrokEffort = effort }
        } else if chat.backend == "claude" {
            if let model = ClaudeLaunch.model(chat.model) { settings.assistantClaudeModel = model }
            if let effort = ClaudeLaunch.effort(chat.effort) { settings.assistantClaudeEffort = effort }
        }
        sessionID = chat.sessionID
        transcript = PanelTranscript.restored(from: chat)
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
        busy = false
        transcript = PanelTranscript()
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
        guard backend == "grok" || backend == "claude" || backend == "local" else { return }
        let id = UUID().uuidString
        let model = PanelLaunch.hasMenus(backend) ? launchModel : ""
        let effort = PanelLaunch.hasMenus(backend) ? launchEffort : ""
        if backend == "grok", !sessionModel.isEmpty, sessionModel != model {
            sessionID = ""
        }
        transcript.appendUser(display, turn: id, model: model, effort: effort, verbatim: verbatim,
                              attachments: attachmentNames, thumbnails: thumbnails)
        busy = true
        activeTurn = id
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
        ]
        if backend == "grok" {
            message["model"] = settings.assistantGrokModel
            message["effort"] = settings.assistantGrokEffort
        } else if backend == "claude" {
            message["model"] = settings.assistantClaudeModel
            message["effort"] = settings.assistantClaudeEffort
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
        let want = panelWantsBridge || settingsWantsBridge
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
    }

    private var hookPath: String {
        (try? FileManager.default
            .url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("start-panel-bridge").path) ?? ""
    }

    private func receiveObject(_ object: [String: Any]) {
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
            archiveTranscript()
        case .error:
            busy = false
            activeTurn = nil
            controlTurn = nil
            archiveTranscript()
        default:
            break
        }
    }

    private func bridgeClosed() {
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
