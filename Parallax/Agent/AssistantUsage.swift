import AppKit
import Foundation

// Usage, context, speed, plan limits, and the commands and files a task made.
//
// - The bridge sends one "usage" event per turn, just before "done" (scripts/parallax-panel.py):
//   tokens in and out, cache reads and writes, reasoning, the CLI's cost estimate, the size of the
//   last request (`context`) and the model's context window when the CLI says.
// - Speed is measured here: output tokens over the time replies and reasoning were streaming,
//   so time spent waiting on page tools or the person does not count.
// - "limits" events carry a plan's windows (Claude's 5-hour and weekly, Codex's from its session
//   log). They are per account, so they are kept app-wide in `AssistantPlanUsage`.

/// What one turn used.
struct PanelUsage: Equatable {
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var reasoning = 0
    /// The CLI's own estimate in dollars. Nil when it doesn't give one; 0 for a local model.
    var cost: Double?
    /// Tokens in the turn's last request: how full the conversation is.
    var context = 0
    /// The model's context window. 0 when the CLI doesn't say.
    var window = 0
    var model = ""

    init() {}

    init(_ object: [String: Any]) {
        func int(_ key: String) -> Int { max(0, (object[key] as? NSNumber)?.intValue ?? 0) }
        input = int("input")
        output = int("output")
        cacheRead = int("cache_read")
        cacheWrite = int("cache_write")
        reasoning = int("reasoning")
        cost = (object["cost"] as? NSNumber)?.doubleValue
        context = int("context")
        window = int("window")
        model = String((object["model"] as? String ?? "").prefix(64))
    }

    /// Everything the model read this turn, cached or not.
    var totalInput: Int { input + cacheRead + cacheWrite }

    static func + (a: PanelUsage, b: PanelUsage) -> PanelUsage {
        var sum = PanelUsage()
        sum.input = a.input + b.input
        sum.output = a.output + b.output
        sum.cacheRead = a.cacheRead + b.cacheRead
        sum.cacheWrite = a.cacheWrite + b.cacheWrite
        sum.reasoning = a.reasoning + b.reasoning
        switch (a.cost, b.cost) {
        case (nil, nil): sum.cost = nil
        default: sum.cost = (a.cost ?? 0) + (b.cost ?? 0)
        }
        sum.context = b.context
        sum.window = b.window > 0 ? b.window : a.window
        sum.model = b.model.isEmpty ? a.model : b.model
        return sum
    }
}

/// Time a turn spent streaming. Gaps longer than `gap` (tool calls, waiting on the person) don't count.
struct PanelStreamClock: Equatable {
    static let gap: TimeInterval = 2
    var last: Date?
    var seconds: TimeInterval = 0

    mutating func tick(_ now: Date = Date()) {
        if let last {
            let step = now.timeIntervalSince(last)
            if step > 0 && step <= Self.gap { seconds += step }
        }
        last = now
    }
}

enum PanelUsageFormat {
    /// 950, 16.5k, 1.2M.
    static func tokens(_ n: Int) -> String {
        if n < 1000 { return "\(n)" }
        if n < 1_000_000 {
            let k = Double(n) / 1000
            return k < 100 ? String(format: "%.1fk", k).replacingOccurrences(of: ".0k", with: "k") : "\(Int(k.rounded()))k"
        }
        let m = Double(n) / 1_000_000
        return String(format: "%.1fM", m).replacingOccurrences(of: ".0M", with: "M")
    }

    static func cost(_ value: Double?) -> String? {
        guard let value else { return nil }
        if value == 0 { return "Free" }
        if value < 0.01 { return "<$0.01" }
        return String(format: "$%.2f", value)
    }

    /// Tokens per second, or nil when the stream was too short to measure.
    static func speed(output: Int, seconds: TimeInterval) -> Double? {
        guard output > 0, seconds >= 0.3 else { return nil }
        return Double(output) / seconds
    }

    /// "16.5k in · 32 out · 45 tok/s · $0.06" under a reply.
    static func line(_ usage: PanelUsage, seconds: TimeInterval) -> String {
        var parts = ["\(tokens(usage.totalInput)) in", "\(tokens(usage.output)) out"]
        if let speed = speed(output: usage.output, seconds: seconds) {
            parts.append("\(Int(speed.rounded())) tok/s")
        }
        if let cost = cost(usage.cost) { parts.append(cost) }
        return parts.joined(separator: " · ")
    }

    static func percent(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded()))%" }
}

extension PanelTranscript {
    /// Every turn's usage added up, for the thread.
    var totalUsage: PanelUsage? {
        let turns = turns().compactMap { usage[$0.id] }
        guard let first = turns.first else { return nil }
        return turns.dropFirst().reduce(first, +)
    }

    /// The latest turn that reported usage: its context is the thread's.
    var latestUsage: PanelUsage? {
        turns().reversed().compactMap { usage[$0.id] }.first
    }

    /// Output tokens over streaming time, across the thread.
    var averageSpeed: Double? {
        var output = 0
        var seconds: TimeInterval = 0
        for turn in turns() {
            guard let u = usage[turn.id], let clock = streaming[turn.id] else { continue }
            output += u.output
            seconds += clock.seconds
        }
        return PanelUsageFormat.speed(output: output, seconds: seconds)
    }

    func usageLine(turn: String) -> String? {
        guard let u = usage[turn] else { return nil }
        return PanelUsageFormat.line(u, seconds: streaming[turn]?.seconds ?? 0)
    }

    mutating func recordUsage(_ value: PanelUsage, turn: String) {
        usage[turn] = usage[turn].map { $0 + value } ?? value
    }
}

// MARK: Plan limits

/// One window of a plan: "5-hour, 66% used, resets 3:00 AM".
struct PlanWindow: Codable, Equatable, Identifiable {
    var id: String { label }
    var label: String
    var used: Double
    /// Seconds since 1970, or 0 when only `resetText` is known.
    var resets: Double
    var resetText: String

    var resetDate: Date? { resets > 0 ? Date(timeIntervalSince1970: resets) : nil }
}

struct PlanLimits: Codable, Equatable {
    var windows: [PlanWindow]
    var note: String
    var fetched: Date
}

/// Plan limits per CLI, app-wide (they belong to the account, not the window). Saved, so the
/// popover has numbers before the first message of a launch; each shows when it was read.
@MainActor
final class AssistantPlanUsage: ObservableObject {
    /// Tests and automation runs keep their numbers out of the real app's settings.
    static let shared = AssistantPlanUsage(defaults: isSandboxRun
        ? UserDefaults(suiteName: "parallax.plan.\(UUID().uuidString)")! : .standard)

    private static var isSandboxRun: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.arguments.contains("-NGAutomation")
    }
    private static let key = "assistantPlanLimits"

    @Published private(set) var limits: [String: PlanLimits] = [:]
    @Published private(set) var refreshing: Set<String> = []
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([String: PlanLimits].self, from: data) {
            limits = saved
        }
    }

    func record(_ object: [String: Any]) {
        guard let backend = object["backend"] as? String, backend.count <= 16 else { return }
        refreshing.remove(backend)
        let windows = (object["windows"] as? [[String: Any]] ?? []).prefix(6).compactMap { raw -> PlanWindow? in
            guard let label = raw["label"] as? String, let used = (raw["used"] as? NSNumber)?.doubleValue else { return nil }
            return PlanWindow(label: String(label.prefix(32)), used: min(max(used, 0), 1),
                              resets: (raw["resets"] as? NSNumber)?.doubleValue ?? 0,
                              resetText: String((raw["reset_text"] as? String ?? "").prefix(60)))
        }
        let note = String((object["note"] as? String ?? "").prefix(160))
        // A reply that says nothing new keeps the numbers already shown.
        if windows.isEmpty, let known = limits[backend], !known.windows.isEmpty { return }
        limits[backend] = PlanLimits(windows: Array(windows), note: note, fetched: Date())
        save()
    }

    func markRefreshing(_ backend: String) { refreshing.insert(backend) }
    func doneRefreshing(_ backend: String) { refreshing.remove(backend) }

    private func save() {
        if let data = try? JSONEncoder().encode(limits) { defaults.set(data, forKey: Self.key) }
    }

    #if DEBUG
    func resetForTesting() { limits = [:]; refreshing = [] }
    #endif
}

// MARK: Commands and files

/// A command the assistant ran, or a file it made, in this task. Shown live in the Activity list.
struct AssistantActivity: Identifiable, Equatable {
    enum Kind: Equatable { case command, file }
    enum State: Equatable { case running, done, failed, stopped, undone }

    var id: String
    var kind: Kind
    var title: String
    var detail = ""
    var output = ""
    var state: State = .running
    var exitCode: Int?
    var seconds: Double?
    var started = Date()
    var turnID = ""
    /// Files: where it was written, and what was there before, so Undo can put it back.
    var fileURL: URL?
    var previous: Data?
    /// It replaced a file too big to keep a copy of, so Undo can't bring that file back.
    var replacedWithoutCopy = false
    var undoError = ""

    var canUndo: Bool { kind == .file && state == .done && fileURL != nil && !replacedWithoutCopy }

    /// The output the list keeps for one command: the end, where results and errors are.
    static let outputLimit = 40_000
}

extension AssistantSession {
    /// The bridge's "command" and "command_output" events for this task's turn.
    func recordCommand(_ object: [String: Any]) {
        guard let run = object["run"] as? String, !run.isEmpty else { return }
        let id = "cmd-\(run)"
        if (object["type"] as? String) == "command_output" {
            guard let index = activity.firstIndex(where: { $0.id == id }),
                  let delta = object["delta"] as? String else { return }
            var output = activity[index].output + delta
            if output.count > AssistantActivity.outputLimit {
                output = "…" + output.suffix(AssistantActivity.outputLimit)
            }
            activity[index].output = output
            return
        }
        let state: AssistantActivity.State
        switch object["state"] as? String {
        case "running": state = .running
        case "stopped": state = .stopped
        default: state = ((object["exit_code"] as? NSNumber)?.intValue ?? 1) == 0 ? .done : .failed
        }
        if let index = activity.firstIndex(where: { $0.id == id }) {
            activity[index].state = state
            activity[index].exitCode = (object["exit_code"] as? NSNumber)?.intValue
            activity[index].seconds = (object["seconds"] as? NSNumber)?.doubleValue
            if let error = object["error"] as? String, !error.isEmpty { activity[index].undoError = error }
        } else {
            activity.append(AssistantActivity(
                id: id, kind: .command, title: String((object["command"] as? String ?? "").prefix(2000)),
                detail: shortFolder(object["cwd"] as? String ?? ""), state: state,
                turnID: object["id"] as? String ?? ""))
        }
    }

    /// create_file wrote `url`. `previous` is what the file held before, if it replaced one.
    func recordFile(_ url: URL, bytes: Int, previous: Data?, replaced: Bool = false) {
        activity.append(AssistantActivity(
            id: "file-\(UUID().uuidString)", kind: .file, title: url.lastPathComponent,
            detail: shortFolder(url.deletingLastPathComponent().path) + " · "
                + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
                + (replaced ? " · replaced a file" : ""),
            state: .done, turnID: activeTurn ?? "", fileURL: url, previous: previous,
            replacedWithoutCopy: replaced && previous == nil))
    }

    /// Puts the file back as it was: a new file goes to the Trash, a replaced one gets its old contents.
    func undoActivity(_ id: String) {
        guard let index = activity.firstIndex(where: { $0.id == id }), activity[index].canUndo,
              let url = activity[index].fileURL else { return }
        do {
            if let previous = activity[index].previous {
                try previous.write(to: url, options: .atomic)
            } else if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
            activity[index].state = .undone
            activity[index].undoError = ""
        } catch {
            activity[index].undoError = "Couldn’t undo: \(error.localizedDescription)"
        }
    }

    func revealActivity(_ id: String) {
        guard let url = activity.first(where: { $0.id == id })?.fileURL,
              FileManager.default.fileExists(atPath: url.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    var runningCommands: Int { activity.filter { $0.kind == .command && $0.state == .running }.count }

    private func shortFolder(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let real = NSHomeDirectoryForUser(NSUserName()) ?? home
        for prefix in [real, home] where !prefix.isEmpty && path.hasPrefix(prefix) {
            return "~" + path.dropFirst(prefix.count)
        }
        return path
    }

    /// Asks the bridge for this backend's plan limits. Claude Code answers /usage without a model call.
    func refreshPlanLimits(_ backend: String) {
        let plan = AssistantPlanUsage.shared
        guard !plan.refreshing.contains(backend) else { return }
        guard let port = bridgePort, !bridgeToken.isEmpty else { return }
        plan.markRefreshing(backend)
        sendToBridge(["type": "limits", "id": UUID().uuidString, "backend": backend], port: port)
        Task {
            try? await Task.sleep(for: .seconds(60))
            plan.doneRefreshing(backend)
        }
    }
}
