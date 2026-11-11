import Foundation
import Network

/// One line in the assistant column.
struct PanelTranscript: Equatable {
    struct Item: Equatable, Identifiable {
        enum Role: Equatable { case user, assistant, tool }
        var id: String
        var role: Role
        var text: String
        var turnID: String
        var toolName: String = ""
        var toolDetail: String = ""
        var toolState: String = ""
        var open = false

        var line: String { toolDetail.isEmpty ? toolName : "\(toolName) \(toolDetail)" }
    }

    var items: [Item] = []
    var sessionID = ""
    private var assistantCount = 0
    private var toolCount = 0

    var text: String {
        items.map { item in
            switch item.role {
            case .user, .assistant: return item.text
            case .tool: return item.toolState == "denied" ? "Denied" : item.line
            }
        }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    mutating func appendUser(_ text: String, turn: String) {
        items.append(Item(id: "\(turn)-user", role: .user, text: text, turnID: turn))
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
        case .done(_, let session):
            if !session.isEmpty { sessionID = session }
            for index in items.indices { items[index].open = false }
        case .error(let id, let text):
            closeAssistant(id)
            assistantCount += 1
            items.append(Item(id: "\(id)-e-\(assistantCount)", role: .assistant, text: text, turnID: id))
        }
    }

    private mutating func closeAssistant(_ id: String) {
        if let index = items.lastIndex(where: { $0.turnID == id && $0.role == .assistant && $0.open }) {
            items[index].open = false
        }
    }
}

/// Messages the panel bridge uses for a tool that must run inside the app.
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
    case tool(id: String, name: String, detail: String, state: String)
    case done(id: String, sessionID: String)
    case error(id: String, text: String)

    var id: String {
        switch self {
        case .text(let id, _), .tool(let id, _, _, _), .done(let id, _), .error(let id, _):
            return id
        }
    }

    static func parse(_ object: [String: Any]) -> PanelBridgeEvent? {
        let id = object["id"] as? String ?? ""
        switch object["type"] as? String {
        case "text":
            return .text(id: id, delta: object["delta"] as? String ?? "")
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

struct PanelLinkStatus: Equatable {
    var hookMissing = false
    var grokPath = ""
    var claudePath = ""
    var detail = ""
}

/// Transcript and the localhost client for the assistant column.
@MainActor
final class GrokPanelSession: ObservableObject {
    @Published var draft = ""
    @Published var transcript = PanelTranscript()
    @Published private(set) var busy = false
    @Published private(set) var status = PanelLinkStatus()
    @Published private(set) var composerFocusToken = 0

    private let settings: BrowserSettings
    /// A draft placed by the address bar is already the message. A typed draft is wrapped on Send.
    private var verbatimDraft = false
    private var activeTurn: String?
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
        default: ""
        }
    }

    func placeDraft(_ text: String) {
        verbatimDraft = true
        draft = text
        composerFocusToken += 1
    }

    /// Replaces the composer with a hand-typed question. Drops a placed page brief so Send wraps this once.
    func stageTyped(_ text: String) {
        verbatimDraft = false
        draft = text
    }

    func takeDraft() -> (text: String, verbatim: Bool) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let verbatim = verbatimDraft
        draft = ""
        verbatimDraft = false
        return (text, verbatim)
    }

    func connect(_ backend: String) {
        guard backend == "grok" || backend == "claude" else { return }
        guard (backend == "grok" ? status.grokPath : status.claudePath).isEmpty == false else { return }
        if settings.assistantBackend != backend {
            settings.assistantSessionID = ""
            transcript = PanelTranscript()
            activeTurn = nil
            busy = false
        }
        settings.assistantBackend = backend
    }

    func newChat() {
        if let id = activeTurn {
            socket.send(stopMessage(id))
        }
        activeTurn = nil
        busy = false
        transcript = PanelTranscript()
        settings.assistantSessionID = ""
        draft = ""
        verbatimDraft = false
    }

    func stop() {
        guard let id = activeTurn else { return }
        socket.send(stopMessage(id))
    }

    func beginTurn(display: String, outbound: String) {
        let backend = settings.assistantBackend
        guard backend == "grok" || backend == "claude" else { return }
        let id = UUID().uuidString
        transcript.appendUser(display, turn: id)
        busy = true
        activeTurn = id
        refreshStatus()
        guard !status.hookMissing, let port = linkPort, !linkToken.isEmpty else {
            fail(id, status.hookMissing
                 ? "Run scripts/install.sh once, then update from source"
                 : "The assistant bridge isn't running.")
            return
        }
        let message: [String: Any] = [
            "type": "turn", "id": id, "backend": backend,
            "session": settings.assistantSessionID, "text": outbound, "token": linkToken,
        ]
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
        linkPort = json["port"] as? Int
        linkToken = json["token"] as? String ?? ""
    }

    private var hookPath: String {
        (try? FileManager.default
            .url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("start-panel-bridge").path) ?? ""
    }

    private func receiveObject(_ object: [String: Any]) {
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
                settings.assistantSessionID = session
                transcript.sessionID = session
            }
            busy = false
            activeTurn = nil
        case .error:
            busy = false
            activeTurn = nil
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
                case .failed:
                    self.ready = false
                    self.onClosed?()
                default:
                    break
                }
            }
        }
        connection.start(queue: .main)
        receive(connection, generation: generation)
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
                    self.ready = false
                    self.onClosed?()
                } else {
                    self.receive(connection, generation: generation)
                }
            }
        }
    }
}
