import Foundation

/// The column's mode, as in Comet. Search answers and works in tabs the way the column always has.
/// Computer may also make things on the Mac. So far that is one thing: a new file the person saves
/// themselves. Each window starts in Search, so a new window never acts on the Mac without being asked.
enum AssistantMode: String, CaseIterable, Equatable {
    case search
    case computer

    var title: String {
        switch self {
        case .search: "Search"
        case .computer: "Computer"
        }
    }

    var symbol: Lucide {
        switch self {
        case .search: .search
        case .computer: .laptop
        }
    }

    var help: String {
        switch self {
        case .search: "Search: answer questions and work in your tabs"
        case .computer: "Computer: can also create files and run commands on your Mac. You approve each one."
        }
    }

    /// A line added to the next message when the CLI session has not heard this mode yet, so a
    /// switch mid-thread reaches the model. Nil when nothing needs saying (a new chat in Search).
    static func note(_ mode: AssistantMode, previous: AssistantMode?) -> String? {
        guard mode != previous else { return nil }
        switch mode {
        case .computer:
            return """
            (Mode: Computer. You can act on the person's Mac with two tools. Each call shows them exactly what will happen and waits for their OK. \
            create_file with name and content makes a new text file; they pick the folder in a save panel. \
            run_command with command (and optional cwd) runs one zsh command in their login shell and returns its output and exit code. \
            Commands get no input, so use non-interactive flags, and they stop after 10 minutes. \
            Run commands yourself instead of telling the person to type them, but only for what they asked. Do not mention this note.)
            """
        case .search:
            // A new chat starts in Search and the tool says so if called. Only a switch back needs a word.
            guard previous != nil else { return nil }
            return "(Mode: Search. create_file and run_command are off. If the person wants a file made or a command run, ask them to switch the column to Computer. Do not mention this note.)"
        }
    }
}

/// A file the assistant asked to create, checked before the person sees the save panel.
struct AssistantFileDraft: Equatable {
    let name: String
    let content: String

    /// Bigger files are refused. The tool is for notes, lists, code and data the assistant writes.
    static let maxBytes = 1_000_000

    /// Types that run when opened from Finder. The assistant may not hand the person one of these.
    static let blockedExtensions: Set<String> = [
        "app", "command", "tool", "sh", "zsh", "bash", "csh", "ksh", "fish", "terminal", "scpt", "scptd",
        "applescript", "workflow", "action", "pkg", "mpkg", "dmg", "exe", "msi", "bat", "cmd", "com", "jar",
        "dylib", "so", "kext", "plugin", "bundle", "prefpane", "saver", "webloc", "inetloc", "fileloc",
        "mobileconfig", "url", "lnk", "desktop", "osax",
    ]

    enum Problem: Error, Equatable {
        case noContent
        case tooLarge
        case blockedType(String)

        var message: String {
            switch self {
            case .noContent: "Need content for the file"
            case .tooLarge: "That file is over 1 MB. Make it smaller."
            case .blockedType(let ext): "Groyp Surfer won't create .\(ext) files: they can run code when opened."
            }
        }
    }

    /// A safe file name: no folders, no leading dot, no control characters, at most 120 characters.
    /// The extension is kept. An empty name becomes "Untitled.txt"; a name with no extension gets ".txt".
    static func cleanName(_ raw: String) -> String {
        let last = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        var name = String(last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0 != ":" })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "Untitled.txt" }
        if (name as NSString).pathExtension.isEmpty { name += ".txt" }
        if name.count > 120 {
            let ext = (name as NSString).pathExtension
            let stem = (name as NSString).deletingPathExtension
            name = String(stem.prefix(max(1, 119 - ext.count))) + "." + ext
        }
        return name
    }

    static func make(name: String?, content: String?) -> Result<AssistantFileDraft, Problem> {
        guard let content, !content.isEmpty else { return .failure(.noContent) }
        guard content.utf8.count <= maxBytes else { return .failure(.tooLarge) }
        let clean = cleanName(name ?? "")
        let ext = (clean as NSString).pathExtension.lowercased()
        if blockedExtensions.contains(ext) { return .failure(.blockedType(ext)) }
        return .success(AssistantFileDraft(name: clean, content: content))
    }

    var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: Int64(content.utf8.count), countStyle: .file)
    }
}

/// A shell command the assistant asked to run, checked before the person sees it.
struct AssistantCommand: Equatable {
    let command: String
    /// The folder it runs in, as given ("~" by default). The bridge expands it.
    let cwd: String

    static let maxLength = 4_000

    enum Problem: Error, Equatable {
        case empty
        case tooLong
        case badFolder

        var message: String {
            switch self {
            case .empty: "Need a command"
            case .tooLong: "That command is over 4,000 characters. Write a script with create_file instead."
            case .badFolder: "cwd must be an absolute path or start with ~"
            }
        }
    }

    static func make(command: String?, cwd: String?) -> Result<AssistantCommand, Problem> {
        let text = (command ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.unicodeScalars.contains(where: { $0 == "\u{0}" }) else { return .failure(.empty) }
        guard text.count <= maxLength else { return .failure(.tooLong) }
        let folder = (cwd ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if folder.isEmpty { return .success(AssistantCommand(command: text, cwd: "~")) }
        guard folder.hasPrefix("/") || folder == "~" || folder.hasPrefix("~/") else { return .failure(.badFolder) }
        return .success(AssistantCommand(command: text, cwd: folder))
    }

    /// Programs that run whatever code they are given, or overwrite, move, or delete files.
    /// "Always allow python3" would allow anything, so these are only ever allowed once.
    static let onceOnly: Set<String> = [
        "curl", "wget", "cp", "tee", "ln", "truncate", "install", "ditto", "git-shell",
        "sh", "bash", "zsh", "fish", "csh", "tcsh", "ksh", "dash", "env", "exec", "eval", "source", ".", "xargs",
        "sudo", "doas", "su", "nohup", "time", "nice", "command", "builtin", "open", "osascript", "python", "python3",
        "python2", "node", "deno", "bun", "ruby", "perl", "php", "lua", "swift", "osacompile", "awk", "gawk", "sed",
        "find", "tclsh", "expect", "screen", "tmux", "script", "watch", "launchctl", "defaults", "crontab", "security",
        "ssh", "scp", "rsync", "rm", "rmdir", "mv", "dd", "chmod", "chown", "kill", "killall", "pkill", "shutdown", "reboot",
    ]

    /// Characters that chain, redirect, substitute or background. A command with any of them is never
    /// matched by an always-allow, so "ollama pull x; rm -rf ~" can't ride on "ollama pull".
    private static let compoundMarks: [String] = [";", "&", "|", "`", "$(", ">", "<", "\n", "\r", "\\"]

    /// What "Always allow" remembers: the program and its first non-flag word ("ollama pull",
    /// "brew install", "git status"), or the program alone when that is the whole command. Nil when
    /// the command can't be always-allowed: it chains or redirects, runs an interpreter or a tool that
    /// writes or deletes files, sets variables, starts with an option, or has a warning.
    var allowKey: String? {
        guard warnings.isEmpty, !Self.compoundMarks.contains(where: { command.contains($0) }) else { return nil }
        let words = command.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let program = words.first, !program.contains("="), !program.contains("/"),
              !program.contains("$"), !program.contains("*"), !program.contains("~"),
              !Self.onceOnly.contains(program.lowercased()) else { return nil }
        // A bare program ("ls") is its own key. Otherwise the second word must be a plain subcommand:
        // options before it ("git -c x=y status") can change what the program runs, so those ask each time.
        guard words.count > 1 else { return program }
        let sub = words[1]
        guard !sub.hasPrefix("-"),
              sub.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }) else { return nil }
        return "\(program) \(sub)"
    }

    /// True when a saved always-allow covers this command. Same rules as `allowKey`, so a key only
    /// ever matches a simple command of the same program and subcommand.
    func isAllowed(by keys: [String]) -> Bool {
        guard let key = allowKey else { return false }
        return keys.contains(key)
    }

    /// Plain-language flags shown above Run, so the riskier commands stand out. Not a blocklist:
    /// the person decides, and a command with no flags still needs their OK.
    var warnings: [String] {
        let lower = command.lowercased()
        let words = Set(lower.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.")).inverted))
        var out: [String] = []
        if words.contains("sudo") || words.contains("doas") { out.append("Asks for administrator rights. It has no way to take your password, so it will likely fail.") }
        if words.contains("rm") || words.contains("rmdir") || words.contains("unlink") || lower.contains("--delete") || words.contains("shred")
            || lower.contains("rmtree") || lower.contains("os.remove") || lower.contains("fs.rm") || lower.contains(".unlink(") {
            out.append("Deletes files.")
        }
        if lower.range(of: #"(curl|wget)[^|;&]*\|\s*(sudo\s+)?(ba|z|fi)?sh\b"#, options: .regularExpression) != nil {
            out.append("Downloads a script and runs it.")
        }
        if words.contains("chmod") || words.contains("chown") || words.contains("xattr") { out.append("Changes file permissions or attributes.") }
        if words.contains("defaults") || words.contains("launchctl") || words.contains("crontab") || words.contains("osascript")
            || lower.contains(".zshrc") || lower.contains(".bash_profile") || lower.contains("launchagents") {
            out.append("Changes settings or what runs at login.")
        }
        if words.contains("ssh") || words.contains("scp") || words.contains("security") || lower.contains(".ssh/") || lower.contains("keychain") {
            out.append("Touches keys, passwords, or remote machines.")
        }
        return out
    }
}
