import Foundation

/// A command the assistant asked to run, as the column shows it: a card in the conversation with the
/// command, a plain summary, and Run / Skip / Always allow. It stays in the chat after the answer,
/// and the command's output fills in below it.
struct CommandApproval: Identifiable, Equatable {
    enum Decision: Equatable {
        /// Waiting for Run or Skip.
        case pending
        /// The person pressed Run.
        case ran
        /// The person pressed Always allow for this key.
        case always(String)
        /// A saved always-allow covered it, so nobody was asked.
        case allowedBefore(String)
        /// Computer mode's auto mode ran it.
        case auto
        case skipped
        /// Nobody answered in time.
        case timedOut

        var approved: Bool {
            switch self {
            case .ran, .always, .allowedBefore, .auto: true
            case .pending, .skipped, .timedOut: false
            }
        }
    }

    let id: String
    let turnID: String
    let command: String
    let cwd: String
    /// Groyp Surfer's own description, worked out from the command text.
    let summary: String
    /// What the assistant said the command is for. Its words, not Groyp Surfer's: shown as such.
    let note: String
    let warnings: [String]
    /// The program and subcommand Always allow would remember. Nil when it isn't offered.
    let allowKey: String?
    /// Earlier in this reply the assistant read a page that tries to instruct it.
    let flagged: Bool
    var decision: Decision

    init(command: AssistantCommand, turnID: String, note: String, allowKey: String?, flagged: Bool,
         decision: Decision = .pending) {
        id = UUID().uuidString
        self.turnID = turnID
        self.command = command.command
        cwd = command.cwd
        summary = command.summary
        self.note = String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        warnings = command.warnings
        self.allowKey = allowKey
        self.flagged = flagged
        self.decision = decision
    }

    var lineCount: Int { command.split(separator: "\n", omittingEmptySubsequences: false).count }
}

extension AssistantSession {
    /// Adds the card and waits for Run, Skip or Always allow. No answer in `commandWait` is `.timedOut`.
    /// Stop, the reply ending, or a new chat answers Skip.
    func askToRun(_ card: CommandApproval) async -> CommandApproval.Decision {
        commandCards.append(card)
        let id = card.id
        Task { [weak self] in
            try? await Task.sleep(for: Self.commandWait)
            self?.resolveCommand(id, .timedOut)
        }
        return await withCheckedContinuation { cont in commandWaiters[id] = cont }
    }

    /// A command that ran without asking (always-allowed or auto mode) still gets its card, so its output shows.
    func recordCommandCard(_ card: CommandApproval) {
        commandCards.append(card)
    }

    func resolveCommand(_ id: String, _ decision: CommandApproval.Decision) {
        guard let waiter = commandWaiters.removeValue(forKey: id) else { return }
        if let index = commandCards.firstIndex(where: { $0.id == id }) {
            commandCards[index].decision = decision
        }
        waiter.resume(returning: decision)
    }

    /// Skips every card still waiting.
    func skipPendingCommands() {
        for id in Array(commandWaiters.keys) { resolveCommand(id, .skipped) }
    }

    var pendingCommand: CommandApproval? { commandCards.last { $0.decision == .pending } }

    /// This turn's cards, each with the run the bridge reported for it once it started.
    func commandCards(turn: String) -> [(card: CommandApproval, run: AssistantActivity?)] {
        let cards = commandCards.filter { $0.turnID == turn }
        guard !cards.isEmpty else { return [] }
        var runs = activity.filter { $0.kind == .command && $0.turnID == turn }
        return cards.map { card in
            guard card.decision.approved,
                  let index = runs.firstIndex(where: { $0.title == String(card.command.prefix(2000)) }) else {
                return (card, nil)
            }
            return (card, runs.remove(at: index))
        }
    }
}

// MARK: Plain summary

extension AssistantCommand {
    /// One plain line on what the command does, from its own text: "Runs a 48-line Python script",
    /// "Installs wget with Homebrew". A guess from the program name, never the assistant's words.
    var summary: String {
        let lines = command.split(separator: "\n", omittingEmptySubsequences: false).count
        let first = command.split(separator: "\n").first.map(String.init) ?? command
        let steps = Self.steps(first)
        // Skip "cd folder &&" and "FOO=bar" so the summary names what actually runs.
        let main = steps.first { step in
            let word = step.split(separator: " ").first.map(String.init) ?? ""
            return word != "cd" && !word.contains("=")
        } ?? steps.first ?? first
        var words = main.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        while let w = words.first, w.contains("="), !w.hasPrefix("-") { words.removeFirst() }
        if let w = words.first, ["sudo", "time", "nohup", "env", "command", "exec"].contains(w) { words.removeFirst() }
        let program = ((words.first ?? "") as NSString).lastPathComponent.lowercased()
        let args = Array(words.dropFirst())
        let sub = args.first { !$0.hasPrefix("-") } ?? ""
        let rest = args.filter { !$0.hasPrefix("-") }.dropFirst().prefix(3).joined(separator: " ")
        let script = lines > 1 || command.contains("<<")

        var text: String
        switch program {
        case "python", "python3", "python2":
            text = script ? "Runs a Python script" : (args.contains("-c") ? "Runs a line of Python" : (sub.isEmpty ? "Starts Python" : "Runs the Python file \(sub)"))
            if args.contains("-m"), let module = args.drop(while: { $0 != "-m" }).dropFirst().first { text = "Runs the Python module \(module)" }
        case "node", "deno", "bun":
            text = script || args.contains("-e") ? "Runs JavaScript code" : (sub.isEmpty ? "Starts \(program)" : "Runs the script \(sub)")
        case "ruby", "perl", "php", "lua", "swift", "osascript":
            text = script ? "Runs a \(Self.language(program)) script" : "Runs \(Self.language(program)) code"
        case "sh", "bash", "zsh", "fish":
            text = sub.isEmpty || script ? "Runs a shell script" : "Runs the shell script \(sub)"
        case "brew":
            switch sub {
            case "install": text = rest.isEmpty ? "Installs software with Homebrew" : "Installs \(rest) with Homebrew"
            case "uninstall", "remove", "rm": text = "Removes \(rest.isEmpty ? "software" : rest) with Homebrew"
            case "upgrade", "update": text = "Updates Homebrew software"
            case "list", "info", "search": text = "Looks up Homebrew software"
            default: text = "Runs Homebrew\(sub.isEmpty ? "" : " \(sub)")"
            }
        case "pip", "pip3", "uv", "pipx":
            text = sub == "install" ? "Installs the Python package\(rest.contains(" ") ? "s" : "") \(rest)" : "Runs \(program) \(sub)"
        case "npm", "pnpm", "yarn", "npx":
            text = ["install", "i", "add", "ci"].contains(sub) ? "Installs JavaScript packages\(rest.isEmpty ? "" : ": \(rest)")"
                : (["run", "test", "start", "build"].contains(sub) ? "Runs the project’s \(sub == "run" ? rest : sub) script" : "Runs \(program) \(sub)")
        case "git": text = sub.isEmpty ? "Runs git" : "Runs git \(sub)"
        case "ls", "tree": text = "Lists files"
        case "cat", "head", "tail", "less", "more", "bat": text = "Shows what’s in \(sub.isEmpty ? "a file" : sub)"
        case "mkdir": text = "Makes the folder \(sub)"
        case "touch": text = "Creates the file \(sub)"
        case "rm", "rmdir", "trash": text = "Deletes \(sub.isEmpty ? "files" : sub)"
        case "mv": text = "Moves or renames files"
        case "cp", "rsync", "ditto": text = "Copies files"
        case "curl", "wget":
            let host = args.compactMap { URL(string: $0)?.host() }.first
            text = host.map { "Downloads from \($0)" } ?? "Downloads from the web"
        case "open": text = "Opens \(sub.isEmpty ? "a file or app" : sub)"
        case "find", "fd", "mdfind": text = "Searches for files"
        case "grep", "rg", "ag": text = "Searches inside files"
        case "ollama": text = sub == "pull" ? "Downloads the model \(rest) with Ollama" : "Runs ollama \(sub)"
        case "make", "xcodebuild", "swift-build", "cargo", "go":
            text = "Runs \(program)\(sub.isEmpty ? "" : " \(sub)")"
        case "": text = "Runs a command"
        default: text = "Runs \(program)\(sub.isEmpty || sub.count > 24 ? "" : " \(sub)")"
        }
        if lines > 1 {
            if text.hasPrefix("Runs a "), text.hasSuffix(" script") {
                text = "Runs a \(lines)-line " + text.dropFirst("Runs a ".count)
            } else {
                text += " (\(lines) lines)"
            }
        }
        let more = steps.count - 1 - (steps.firstIndex(of: main) ?? 0)
        if more > 0 { text += ", then \(more) more step\(more == 1 ? "" : "s")" }
        return text
    }

    private static func language(_ program: String) -> String {
        switch program {
        case "osascript": "AppleScript"
        case "php": "PHP"
        default: program.prefix(1).uppercased() + program.dropFirst()
        }
    }

    /// The first line split at && || ; and |, outside quotes.
    private static func steps(_ line: String) -> [String] {
        var out: [String] = []
        var current = ""
        var quote: Character?
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                current.append(c)
                if c == q { quote = nil }
            } else if c == "'" || c == "\"" {
                quote = c
                current.append(c)
            } else if c == ";" || c == "|" || (c == "&" && i + 1 < chars.count && chars[i + 1] == "&") {
                if !current.trimmingCharacters(in: .whitespaces).isEmpty { out.append(current.trimmingCharacters(in: .whitespaces)) }
                current = ""
                if i + 1 < chars.count, chars[i + 1] == c { i += 1 }
            } else {
                current.append(c)
            }
            i += 1
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty { out.append(current.trimmingCharacters(in: .whitespaces)) }
        return out
    }
}

// MARK: Highlighting

/// A light shell and script highlighter for the command card: comments, strings, keywords, flags,
/// variables, numbers, and the program name. Good enough to read a command at a glance, not a parser.
enum CommandSyntax {
    enum Kind: Equatable { case plain, program, keyword, string, comment, flag, variable, number }

    struct Piece: Equatable {
        var text: String
        var kind: Kind
    }

    static let keywords: Set<String> = [
        // shell
        "if", "then", "else", "elif", "fi", "for", "do", "done", "while", "until", "case", "esac", "in",
        "function", "return", "export", "local", "set", "unset", "source",
        // python and friends
        "def", "class", "import", "from", "as", "with", "try", "except", "finally", "raise", "lambda", "pass",
        "break", "continue", "yield", "not", "and", "or", "is", "None", "True", "False", "async", "await",
        "const", "let", "var", "new", "null", "true", "false",
    ]

    static func pieces(_ text: String) -> [Piece] {
        var out: [Piece] = []
        let chars = Array(text)
        var i = 0
        var atCommandStart = true
        func emit(_ s: String, _ kind: Kind) {
            if kind == .plain, let last = out.last, last.kind == .plain { out[out.count - 1].text += s } else { out.append(Piece(text: s, kind: kind)) }
        }
        func isWordChar(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" || c == "-" || c == "." || c == "/" }
        while i < chars.count {
            let c = chars[i]
            // Comments: # at the start or after a space, to the end of the line.
            if c == "#", i == 0 || chars[i - 1].isWhitespace {
                var j = i
                while j < chars.count, chars[j] != "\n" { j += 1 }
                emit(String(chars[i..<j]), .comment)
                i = j
                continue
            }
            // Strings, including Python's triple quotes, which may span lines.
            if c == "'" || c == "\"" {
                let triple = i + 2 < chars.count && chars[i + 1] == c && chars[i + 2] == c
                let close = triple ? 3 : 1
                var j = i + close
                while j < chars.count {
                    if chars[j] == "\\", c == "\"" || triple { j += 2; continue }
                    if triple {
                        if j + 2 < chars.count, chars[j] == c, chars[j + 1] == c, chars[j + 2] == c { j += 3; break }
                    } else if chars[j] == c { j += 1; break }
                    else if chars[j] == "\n", c == "\"" { break }
                    j += 1
                }
                j = min(j, chars.count)
                emit(String(chars[i..<j]), .string)
                i = j
                atCommandStart = false
                continue
            }
            if c == "$" {
                var j = i + 1
                if j < chars.count, chars[j] == "{" {
                    while j < chars.count, chars[j] != "}" { j += 1 }
                    j = min(j + 1, chars.count)
                } else {
                    while j < chars.count, chars[j].isLetter || chars[j].isNumber || chars[j] == "_" { j += 1 }
                }
                emit(String(chars[i..<j]), j > i + 1 ? .variable : .plain)
                i = j
                atCommandStart = false
                continue
            }
            if isWordChar(c) {
                var j = i
                while j < chars.count, isWordChar(chars[j]) { j += 1 }
                let word = String(chars[i..<j])
                let kind: Kind
                if word.hasPrefix("-"), word.count > 1, !(word.dropFirst().allSatisfy(\.isNumber)) { kind = .flag }
                else if keywords.contains(word) { kind = .keyword }
                else if word.allSatisfy({ $0.isNumber || $0 == "." }), word.first?.isNumber == true { kind = .number }
                else if atCommandStart, !word.contains("=") { kind = .program }
                else { kind = .plain }
                emit(word, kind)
                // After a keyword such as "then" or "do", the next word is a command again.
                atCommandStart = kind == .keyword && ["then", "do", "else", "elif", "if", "while", "until"].contains(word)
                i = j
                continue
            }
            // Separators start a new command: newline, ; | && ( `.
            if c == "\n" || c == ";" || c == "|" || c == "&" || c == "(" || c == "`" { atCommandStart = true }
            emit(String(c), .plain)
            i += 1
        }
        return out
    }
}
