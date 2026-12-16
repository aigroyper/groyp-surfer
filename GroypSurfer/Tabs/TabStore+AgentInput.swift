import AppKit
import UniformTypeIdentifiers

/// The person's side of the assistant's uploads and page-opened tabs.
extension TabStore {
    /// Tests and automation answer the upload panel here instead of a person.
    nonisolated(unsafe) static var uploadChooserOverride: ((AgentInput.UploadRequest) -> [URL]?)?

    /// Asks the person which files to upload, in a Mac open panel naming the site and the field.
    /// Nil when they cancel or don't answer within two minutes.
    func chooseUploadFiles(_ request: AgentInput.UploadRequest, window: NSWindow?) async -> [URL]? {
        if let override = Self.uploadChooserOverride { return override(request) }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = request.multiple
        panel.prompt = "Upload"
        let task = agentSession !== assistant ? "Background task “\(agentSession.taskTitle)”: " : ""
        let field = request.field.isEmpty ? "" : " (\(request.field))"
        let why = request.why.isEmpty ? "" : " It says: “\(request.why)”"
        panel.message = "\(task)The assistant wants to upload a file to \(request.site)\(field).\(why) Choose the file to give it, or Cancel."
        let types = request.contentTypes
        if !types.isEmpty { panel.allowedContentTypes = types }
        let host = window ?? NSApp.keyWindow ?? NSApp.mainWindow
        return await withCheckedContinuation { (cont: CheckedContinuation<[URL]?, Never>) in
            var finished = false
            let finish: ([URL]?) -> Void = { urls in
                guard !finished else { return }
                finished = true
                cont.resume(returning: urls)
            }
            if let host {
                panel.beginSheetModal(for: host) { response in finish(response == .OK ? panel.urls : nil) }
            } else {
                panel.begin { response in finish(response == .OK ? panel.urls : nil) }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 120_000_000_000)
                guard !finished else { return }
                if let sheetParent = panel.sheetParent { sheetParent.endSheet(panel, returnCode: .cancel) } else { panel.cancel(nil) }
                finish(nil)
            }
        }
    }

    /// A tab the page opened from the assistant's tab (a target=_blank link, window.open, a cmd-click)
    /// is the assistant's: it closes with its research tabs, and it shows on screen only while the
    /// person is watching the assistant. Returns whether the person should be switched to it.
    func adoptAgentPopup(_ tab: BrowserTab, from opener: BrowserTab) -> Bool? {
        guard let task = agentTask(owning: opener) else { return nil }
        return AgentScope.$session.withValue(task) {
            let follow = personFollowsAgent
            noteAgentOpened(tab)
            return follow
        }
    }
}
