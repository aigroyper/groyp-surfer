#if DEBUG
import AppKit

/// DEBUG automation for Notes. Launch with `-NotesFolder <dir>` so runs never touch real notes.
extension DebugAutomation {
    static func notesCommand(_ cmd: String, _ arg: String, store: TabStore) async {
        let library = NotesLibrary.shared
        let editor: NoteEditorController? = store.selectedTab.map { NoteEditors.controller(for: $0, store: store) }
        switch cmd {
        case "notes":
            store.showNotes()
            log("  notes root=\(library.root.path) pages=\(library.allPages.count)")
        case "notesopen":
            store.openNote(library.root.appendingPathComponent(arg))
        case "openmd":
            store.openMarkdownFile(URL(fileURLWithPath: arg))
        case "notesjs":
            let r = await editor?.evaluate(arg)
            log("  notesjs -> \(String(describing: r))")
        case "notesmd":
            let md = await editor?.currentMarkdown() ?? "nil"
            log("  notesmd doc=\(editor?.document?.url.lastPathComponent ?? "none")\n" + md)
        case "notestree":
            func walk(_ nodes: [NoteNode], _ depth: Int) {
                for n in nodes {
                    log("  " + String(repeating: "  ", count: depth) + (n.kind == .folder ? "[\(n.name)]" : n.name))
                    walk(n.children, depth + 1)
                }
            }
            walk(library.tree, 0)
        case "notestype":
            // Real key events into the editor, one character at a time: ⏎ Return, ⇥ Tab, ⇤ Shift-Tab, ⌘ before ⏎ for ⌘↩.
            guard let web = editor?.webView, let window = web.window else { log("  no editor"); return }
            window.makeFirstResponder(web)
            var command = false
            for ch in arg {
                if ch == "⌘" { command = true; continue }
                var chars = String(ch), code: UInt16 = 0, flags: NSEvent.ModifierFlags = command ? [.command] : []
                switch ch {
                case "⏎": chars = "\r"; code = 36
                case "⇥": chars = "\t"; code = 48
                case "⇤": chars = "\t"; code = 48; flags.insert(.shift)
                default: break
                }
                command = false
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, characters: chars,
                                                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                        if type == .keyDown { web.keyDown(with: e) } else { web.keyUp(with: e) }
                    }
                }
                try? await Task.sleep(for: .milliseconds(40))
            }
        case "notesexport":
            // notesexport:<pdf|html|markdown>,<everything|nofiles>,<out path>
            let parts = arg.components(separatedBy: ",")
            guard parts.count >= 3, let editor, let doc = editor.document else { log("  no note"); return }
            var options = NoteExportOptions()
            options.format = NoteExportOptions.Format(rawValue: parts[0]) ?? .pdf
            options.content = parts[1] == "nofiles" ? .noFiles : .everything
            let md = NotesLibrary.shared.read(doc.url) ?? ""
            let html = await editor.evaluate("notes.exportHTML(\(options.excludesImages))") as? String ?? ""
            let zip = options.format == .markdown && !options.excludesImages && md.contains("](")
            let result = await NoteExporter.write(options, markdown: md, bodyHTML: html, note: doc.url,
                                                  title: doc.url.deletingPathExtension().lastPathComponent, zip: zip,
                                                  to: URL(fileURLWithPath: parts[2]), window: store.window)
            log("  export -> \(result)")
        case "notesexportdialog":
            log("  export dialog opened \(NoteExportHost.debugOpenCount) times")
        case "notesclip":
            store.clipToNotes()
        default:
            break
        }
    }
}
#endif
