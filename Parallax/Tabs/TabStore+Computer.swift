import AppKit
import UniformTypeIdentifiers

/// What the assistant may do on the Mac in Computer mode. Each action is approved by the person in
/// a native panel that shows what will happen; the panel is also what grants the sandbox access.
extension TabStore {
    /// Auto mode for the call in progress: Computer mode with Settings → Assistant access ▸ Auto mode
    /// on, in a reply that hasn't read a page that tries to instruct the assistant.
    var agentAutoApproves: Bool {
        settings.assistantComputerAuto && agentSession.mode == .computer && !agentSession.turnReadFlaggedPage
    }

    /// How long the save panel waits before Parallax gives up and denies. Under the bridge's
    /// 120 s call timeout, so the model hears a denial rather than a dropped call.
    static let assistantFileWait: UInt64 = 100_000_000_000

    /// Shows a save panel for a file the assistant wrote. Cancel, or no answer in 100 s, denies.
    /// The person chooses the folder and name; macOS asks before replacing an existing file.
    func saveAssistantFile(_ draft: AssistantFileDraft) async -> [String: Any] {
        if agentAutoApproves, let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            return saveAssistantFileAutomatically(draft, in: folder)
        }
        let panel = NSSavePanel()
        panel.title = "Save File from Assistant"
        panel.message = "\(agentName(for: .panel)) wants to create this file (\(draft.sizeLabel)). Choose where to save it, or Cancel."
        if agentSession.turnReadFlaggedPage {
            panel.message += " Careful: this reply read a page with text that tries to instruct the assistant."
        }
        panel.prompt = "Save"
        panel.nameFieldStringValue = draft.name
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.accessoryView = Self.filePreview(draft.content)

        let host = window ?? NSApp.keyWindow
        let response: NSApplication.ModalResponse = await withCheckedContinuation { cont in
            var finished = false
            let finish: (NSApplication.ModalResponse) -> Void = { response in
                guard !finished else { return }
                finished = true
                cont.resume(returning: response)
            }
            if let host {
                panel.beginSheetModal(for: host) { finish($0) }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: Self.assistantFileWait)
                    guard !finished else { return }
                    host.endSheet(panel, returnCode: .abort)
                    finish(.abort)
                }
            } else {
                finish(panel.runModal())
            }
        }
        switch response {
        case .OK:
            guard let url = panel.url else { return ["ok": false, "error": "You denied this action"] }
            // Replacing a file keeps its old contents (up to 5 MB), so the Activity list can undo it.
            let existed = FileManager.default.fileExists(atPath: url.path)
            let previous = existed ? Self.previousContents(of: url) : nil
            do {
                try draft.content.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                return ["ok": false, "error": "Couldn’t save the file: \(error.localizedDescription)"]
            }
            agentSession.recordFile(url, bytes: draft.content.utf8.count, previous: previous, replaced: existed)
            post(Notice(text: "Saved \(url.lastPathComponent)", symbol: .fileText, kind: .success,
                        actionTitle: "Show in Finder", action: { NSWorkspace.shared.activateFileViewerSelecting([url]) }))
            return ["ok": true, "path": url.path, "name": url.lastPathComponent, "bytes": draft.content.utf8.count]
        case .abort:
            // "denied this action" is what the bridge looks for to mark the tool line denied.
            return ["ok": false, "error": "Nobody answered in time, so Parallax denied this action"]
        default:
            return ["ok": false, "error": "You denied this action"]
        }
    }

    /// Auto mode: the file goes to Downloads under its own name, never over an existing file.
    func saveAssistantFileAutomatically(_ draft: AssistantFileDraft, in folder: URL) -> [String: Any] {
        let url = Self.freeFileURL(draft.name, in: folder)
        do {
            try draft.content.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            return ["ok": false, "error": "Couldn’t save the file: \(error.localizedDescription)"]
        }
        AgentAudit.record(tool: "create_file", host: "", caller: .panel, decision: "auto: \(url.lastPathComponent)")
        agentSession.recordFile(url, bytes: draft.content.utf8.count, previous: nil)
        post(Notice(text: "Saved \(url.lastPathComponent) to Downloads", symbol: .fileText, kind: .success,
                    actionTitle: "Show in Finder", action: { NSWorkspace.shared.activateFileViewerSelecting([url]) }))
        return ["ok": true, "path": url.path, "name": url.lastPathComponent, "bytes": draft.content.utf8.count]
    }

    nonisolated static func previousContents(of url: URL) -> Data? {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= 5_000_000 else { return nil }
        return try? Data(contentsOf: url)
    }

    /// `notes.md`, or `notes 2.md`, `notes 3.md`… when that name is taken, as Finder does.
    nonisolated static func freeFileURL(_ name: String, in folder: URL) -> URL {
        let first = folder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: first.path) else { return first }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        for n in 2...999 {
            let candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return folder.appendingPathComponent("\(base) \(UUID().uuidString.prefix(8))" + (ext.isEmpty ? "" : ".\(ext)"))
    }

    /// Asks before the bridge runs a shell command: Deny (the default button), Allow once, or Always
    /// allow its program and subcommand. No answer in 100 s denies. A command an always-allow covers
    /// runs without asking. Approval only says yes; the bridge runs the text it sent, the text shown here.
    func approveAssistantCommand(_ command: AssistantCommand) async -> [String: Any] {
        let approved: [String: Any] = ["ok": true, "approved": true, "command": command.command, "cwd": command.cwd]
        // After a page that tried to instruct the assistant, every command asks, even always-allowed ones.
        let flagged = agentSession.turnReadFlaggedPage
        if !flagged, command.isAllowed(by: settings.allowedCommands) {
            AgentAudit.record(tool: "run_command", host: "", caller: .panel,
                              decision: "always (\(command.allowKey ?? "")): \(command.command.prefix(200))")
            return approved
        }
        // Auto mode runs it without asking. A command with a risk flag still asks, unless the person turned that off.
        if agentAutoApproves, !settings.assistantAutoAsksRisky || command.warnings.isEmpty {
            AgentAudit.record(tool: "run_command", host: "", caller: .panel, decision: "auto: \(command.command.prefix(200))")
            return approved
        }
        let title = "\(agentName(for: .panel)) wants to run a command"
        let key = profile.persistsSession && !flagged ? command.allowKey : nil
        var options = ["Deny", "Allow once"]
        if let key { options.append("Always allow “\(key)”") }
        var message = command.command + "\n\nIn: \(command.cwd)"
        if flagged {
            message += "\n\n⚠︎ Earlier in this reply the assistant read a page with text that tries to instruct it. Make sure this command is something you asked for."
        }
        let warnings = command.warnings
        if !warnings.isEmpty {
            message += "\n\n" + warnings.map { "⚠︎ \($0)" }.joined(separator: "\n")
        }
        message += "\n\nIt runs as you, with no input, for up to 10 minutes. Stop in the column ends it."
        if let key { message += " Always allow runs later “\(key)” commands without asking; remove it in Settings → Assistant." }
        let index = await withCheckedContinuation { (cont: CheckedContinuation<Int, Never>) in
            var finished = false
            let finish: (Int) -> Void = { choice in
                guard !finished else { return }
                finished = true
                cont.resume(returning: choice)
            }
            prompter.choose(title: title, message: message, options: options) { choice in
                Task { @MainActor in finish(choice) }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: Self.assistantFileWait)
                if !finished { prompter.withdrawChoice(title: title) }
                finish(-1)
            }
        }
        switch index {
        case 1:
            AgentAudit.record(tool: "run_command", host: "", caller: .panel, decision: "allow once: \(command.command.prefix(200))")
            return approved
        case 2 where key != nil:
            if let key { settings.allowCommand(key, profile: profile) }
            AgentAudit.record(tool: "run_command", host: "", caller: .panel,
                              decision: "always (\(key ?? "")): \(command.command.prefix(200))")
            return approved
        case -1:
            return ["ok": false, "error": "Nobody answered in time, so Parallax denied this action"]
        default:
            return ["ok": false, "error": "You denied this action"]
        }
    }

    /// The first lines of the file, read-only, so the person sees what they are saving.
    private static func filePreview(_ content: String) -> NSView {
        let width: CGFloat = 480
        let height: CGFloat = 180
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
        var shown = lines.prefix(200).joined(separator: "\n")
        if shown.count > 20_000 { shown = String(shown.prefix(20_000)) }
        if lines.count > 200 || content.count > shown.count { shown += "\n…" }

        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: height)
        scroll.borderType = .lineBorder
        scroll.hasVerticalScroller = true
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.isSelectable = true
            text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            text.textContainerInset = NSSize(width: 6, height: 6)
            text.string = shown
        }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width + 32, height: height + 24))
        scroll.frame.origin = NSPoint(x: 16, y: 12)
        container.addSubview(scroll)
        return container
    }
}
