import SwiftUI

/// Settings ▸ Assistant: the assistant column, its access to tabs, the local model and the side panel.
struct AssistantSettingsPage: View {
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings

    var body: some View {
        AssistantSettings(store: store, panel: store.assistant)
        SettingsCard(title: "Local model",
                     footer: "A local model (Ollama) holds several GB of memory while it's loaded. With this on, Groyp Surfer unloads it as soon as each reply finishes, so the next reply takes a few extra seconds to start. With it off, Ollama keeps it loaded for 5 minutes.") {
            ToggleRow(title: "Unload the local model after each reply", isOn: $settings.assistantLocalUnload)
        }
        SidePanelSettings()
    }
}

/// Grok Build, Claude Code, Codex, Cursor, or a local model for the assistant column.
struct AssistantSettings: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @ObservedObject var panel: AssistantSession
    /// Local copy so typing does not rebuild the editor from the published value.
    @State private var preamble: String
    @State private var audit: [AgentAudit.Entry] = []
    @State private var blockDraft = ""
    @State private var injections: [InjectionLog.Entry] = []

    init(store: TabStore, panel: AssistantSession) {
        self.store = store
        self.settings = store.settings
        self.panel = panel
        _preamble = State(initialValue: store.settings.assistantPreamble)
    }

    /// The sites list, without the every-site read grant (that one is the switch above it).
    private var sitesWithGrants: [String] {
        store.settings.agentAllowedHosts.filter { $0 != AgentGrants.everySite }
    }

    private var readEverySite: Binding<Bool> {
        Binding(
            get: { store.settings.agentGrants(for: store.profile).readsEverySite },
            set: { store.settings.setReadEverySite($0, profile: store.profile) }
        )
    }

    var body: some View {
        SettingsCard(title: "Assistant",
                     footer: "The column chats with Grok Build (cloud: xAI), Claude Code (cloud: Anthropic), Codex (cloud: OpenAI), Cursor CLI (cloud: Cursor), or an OpenAI-compatible model server on this Mac (on-device). The CLIs run here, signed in with your own plan, but send your messages, and any tab you share, to their company's servers. Connect is available when that program is installed, or after Check reaches the local server. Run scripts/install.sh once if the column asks for it.") {
            ForEach(AssistantCLI.all, id: \.id) { cli in
                backendRow(cli)
                RowDivider()
            }
            localBackend
            if panel.status.hookMissing {
                Text(panel.status.detail)
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textSecondary)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
        }
        SettingsCard(title: "Tab watches",
                     footer: "Ask the assistant “tell me when Nick goes live” and it watches that tab: Groyp Surfer reloads it on a timer, compares the page’s text, and asks a model only when the text changed. Watches last until they fire, you stop them, or Groyp Surfer quits. The list is above the chat in the column.") {
            ToggleRow(title: "Check watches with the local model", isOn: $settings.watchUsesLocal,
                      detail: WatchJudge.local(settings).map { "Recommended. \($0.model) answers each check on this Mac: free, and the page never leaves it." }
                        ?? "Recommended, once a local model is set up above. Until then watches use the chat’s model, and each change it finds is one request on your plan.")
            RowDivider()
            SettingsRow(title: "Check every", detail: "For a new watch, unless you ask for another interval.") {
                Picker("", selection: $settings.watchMinutes) {
                    ForEach(TabWatches.intervalChoices, id: \.self) { minutes in
                        Text(TabWatch.intervalText(minutes).replacingOccurrences(of: "every ", with: "")).tag(minutes)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            RowDivider()
            ToggleRow(title: "Switch to the tab when it happens", isOn: $settings.watchOpensTab,
                      detail: "Brings Groyp Surfer forward on the watched tab, as well as showing the notification. Off: only the notification, which opens the tab when you click it.")
        }
        SettingsCard(title: "Assistant access",
                     footer: "Reads, screenshots, and anything that changes a page ask first. Always-allow is per site; New Tab pages and local files each count as one site. Scripts in the page stay off. In Computer mode, each command asks first unless you always-allowed its program and subcommand (listed with a terminal icon); commands that chain, redirect, delete, or run scripts always ask.") {
            if store.profile.persistsSession {
                ToggleRow(title: "Read any page without asking", isOn: readEverySite,
                          detail: "The assistant can read and screenshot whatever tab it is working in, in this profile. Clicking, typing, and opening pages still ask. Off by default: pages can hold mail, bank details, and other private things.")
                RowDivider()
            }
            if !sitesWithGrants.isEmpty {
                ForEach(sitesWithGrants, id: \.self) { host in
                    HStack {
                        Text(AgentPermission.displayName(host)).font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textSecondary)
                        Spacer()
                        Button("Remove") { store.settings.revokeAgent(host: host) }
                            .buttonStyle(SettingsButtonStyle())
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                RowDivider()
            }
            if !store.settings.allowedCommands.isEmpty {
                ForEach(store.settings.allowedCommands, id: \.self) { key in
                    HStack {
                        Icon(.terminal, size: 13).foregroundStyle(theme.textTertiary)
                        Text(key).font(theme.dataMono(TypeScale.footnote)).foregroundStyle(theme.textSecondary)
                        Spacer()
                        Button("Remove") { store.settings.revokeCommand(key) }
                            .buttonStyle(SettingsButtonStyle())
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                RowDivider()
            }
            ToggleRow(title: "Auto mode in Computer mode", isOn: $settings.assistantComputerAuto,
                      detail: "No approval popups while the column is in Computer mode: the assistant clicks, types and reads your tabs, runs commands, and saves new files to Downloads without asking. Blocked sites stay off limits, and a page that tries to instruct the assistant still pauses it. After you continue past that warning, everything in that reply asks again.")
            if settings.assistantComputerAuto {
                RowDivider()
                ToggleRow(title: "Still ask before risky commands", isOn: $settings.assistantAutoAsksRisky,
                          detail: "In auto mode, commands that delete files, need administrator rights, run downloaded scripts, change login items, or touch keys still ask first.")
            }
            RowDivider()
            blockedSites
            RowDivider()
            injectionGuard
            RowDivider()
            VStack(alignment: .leading, spacing: 6) {
                ForEach(audit.suffix(8)) { entry in
                    Text("\(entry.decision) \(entry.tool) \(entry.host)")
                        .font(theme.dataMono(TypeScale.caption))
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                }
                HStack {
                    Button("Refresh") { audit = AgentAudit.load() }
                        .buttonStyle(SettingsButtonStyle())
                    Button("Clear log") {
                        AgentAudit.clear()
                        audit = []
                    }
                    .buttonStyle(SettingsButtonStyle())
                    .disabled(audit.isEmpty)
                }
            }
            .padding(16)
        }
        .onAppear {
            audit = AgentAudit.load()
            injections = InjectionLog.load()
        }
        SettingsCard(title: "First message",
                     footer: "Groyp Surfer adds this ahead of the first message in a chat. The column still shows only what you typed. A new chat picks up edits. {{tab_title}}, {{tab_url}}, and {{start_page}} fill in from the tab in the Sharing row. Clear the box to send nothing extra.") {
            VStack(alignment: .leading, spacing: 10) {
                TextEditor(text: $preamble)
                    .font(theme.ui(TypeScale.body))
                    .foregroundStyle(theme.text)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(height: 280)
                    .clipped()
                    .background(theme.controlShape.fill(theme.window))
                    .overlay(theme.controlShape.strokeBorder(theme.strokeStrong))
                HStack {
                    Spacer()
                    Button("Reset") { preamble = AssistantPreamble.defaultText }
                        .buttonStyle(SettingsButtonStyle())
                        .disabled(preamble == AssistantPreamble.defaultText)
                }
            }
            .padding(16)
        }
        .onAppear { panel.setSettingsWatch(true) }
        .onDisappear { if !store.isSettingsVisible { panel.setSettingsWatch(false) } }
        .onChange(of: preamble) { _, newValue in
            guard store.settings.assistantPreamble != newValue else { return }
            store.settings.assistantPreamble = newValue
        }
    }

    /// Sites the assistant never reads or touches, even after "Allow for this task" or Always allow.
    private var blockedSites: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Never let the assistant use these sites")
                .font(theme.ui(TypeScale.body))
                .foregroundStyle(theme.text)
            Text("Blocks reading, screenshots, clicking, and opening pages on the site and its subdomains, in every profile. Use it for banking, mail, or work accounts.")
                .font(theme.ui(TypeScale.footnote))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(settings.assistantBlockedSites, id: \.self) { site in
                HStack {
                    Icon(.ban, size: 13).foregroundStyle(theme.textTertiary)
                    Text(site).font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textSecondary)
                    Spacer()
                    Button("Remove") { settings.unblockAssistant(site: site) }
                        .buttonStyle(SettingsButtonStyle())
                }
            }
            HStack(spacing: 8) {
                TextField("bank.com", text: $blockDraft)
                    .textFieldStyle(.plain)
                    .font(theme.ui(TypeScale.footnote))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(theme.controlShape.fill(theme.window))
                    .overlay(theme.controlShape.strokeBorder(theme.strokeStrong))
                    .onSubmit(addBlocked)
                Button("Block", action: addBlocked)
                    .buttonStyle(SettingsButtonStyle())
                    .disabled(AgentPermission.siteKey(blockDraft) == nil)
            }
        }
        .padding(16)
    }

    /// Prompt-injection guard: the switch, sites whose warnings are ignored, and the pages it caught.
    private var injectionGuard: some View {
        VStack(alignment: .leading, spacing: 0) {
            ToggleRow(title: "Warn about pages that try to instruct the assistant", isOn: $settings.assistantInjectionGuard,
                      detail: "Text you can’t see (white on white, tiny, off the page, in comments) is always kept from the assistant. With this on, Groyp Surfer also pauses the reply when a page tells the assistant to ignore its rules, run commands, hide things from you, or send your details, and asks you first. After you continue past a warning, commands and files ask every time.")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(settings.assistantInjectionIgnoredSites, id: \.self) { site in
                    HStack {
                        Icon(.shieldOff, size: 13).foregroundStyle(theme.textTertiary)
                        Text("Warnings ignored on \(AgentPermission.displayName(site))")
                            .font(theme.ui(TypeScale.footnote)).foregroundStyle(theme.textSecondary)
                        Spacer()
                        Button("Remove") { settings.unignoreInjectionWarnings(site: site) }
                            .buttonStyle(SettingsButtonStyle())
                    }
                }
                if !injections.isEmpty {
                    Text("Caught recently")
                        .font(theme.ui(TypeScale.footnote, .semibold))
                        .foregroundStyle(theme.textSecondary)
                        .padding(.top, 4)
                    ForEach(injections.suffix(10).reversed()) { entry in
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(entry.outcome) · \(AgentPermission.displayName(entry.host)) · \(entry.how)")
                                .font(theme.dataMono(TypeScale.caption))
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(1)
                            Text("“\(entry.snippet)”")
                                .font(theme.dataMono(TypeScale.caption))
                                .foregroundStyle(theme.textTertiary)
                                .lineLimit(2)
                                .textSelection(.enabled)
                        }
                    }
                }
                HStack {
                    Button("Refresh") { injections = InjectionLog.load() }
                        .buttonStyle(SettingsButtonStyle())
                    Button("Clear caught pages") {
                        InjectionLog.clear()
                        injections = []
                    }
                    .buttonStyle(SettingsButtonStyle())
                    .disabled(injections.isEmpty)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
    }

    private func addBlocked() {
        if settings.blockAssistant(site: blockDraft) != nil || AgentPermission.siteKey(blockDraft) != nil { blockDraft = "" }
    }

    private var localBackend: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow(title: "Local model", detail: panel.localStatusText) {
                HStack(spacing: 8) {
                    Text(panel.localBadge)
                        .font(theme.ui(TypeScale.caption, .semibold))
                        .labelCase(tracking: 0.6)
                        .foregroundStyle(panel.localFound ? theme.success : theme.textTertiary)
                    if panel.localStartable {
                        Button("Start Ollama") { panel.startLocal() }
                            .buttonStyle(SettingsButtonStyle())
                            .disabled(panel.status.localProbing)
                    } else {
                        Button("Check") { panel.checkLocal() }
                            .buttonStyle(SettingsButtonStyle())
                    }
                    Button(store.settings.assistantBackend == "local" ? "Connected" : "Connect") {
                        panel.connect("local")
                    }
                    .buttonStyle(SettingsButtonStyle(kind: .primary))
                    .disabled(!panel.localReady || store.settings.assistantBackend == "local")
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                LocalPresetPicker(endpoint: $settings.assistantLocalURL) { panel.checkLocal() }
                SettingsField(placeholder: BrowserSettings.defaultLocalEndpoint, text: $settings.assistantLocalURL, mono: true)
                SettingsField(placeholder: "Model name", text: $settings.assistantLocalModel, mono: true)
                SettingsField(placeholder: "API key, if the server asks", text: $settings.assistantLocalKey, secure: true)
                if panel.localFound && !panel.status.localModels.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(panel.status.localModels, id: \.self) { name in
                                Button(name) { store.settings.assistantLocalModel = name }
                                    .buttonStyle(.plain)
                                    .font(theme.dataMono(TypeScale.caption))
                                    .foregroundStyle(store.settings.assistantLocalModel == name ? theme.text : theme.textSecondary)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }

    private func backendRow(_ cli: AssistantCLI.Info) -> some View {
        let backend = cli.id
        let path = panel.status.path(backend)
        return SettingsRow(title: cli.name, detail: path.isEmpty ? "Not found. \(cli.install)" : shortPath(path)) {
            HStack(spacing: 8) {
                Text(path.isEmpty ? "Not found" : "Found")
                    .font(theme.ui(TypeScale.caption, .semibold))
                    .labelCase(tracking: 0.6)
                    .foregroundStyle(path.isEmpty ? theme.textTertiary : theme.success)
                Button(store.settings.assistantBackend == backend ? "Connected" : "Connect") {
                    panel.connect(backend)
                }
                .buttonStyle(SettingsButtonStyle(kind: .primary))
                .disabled(path.isEmpty || store.settings.assistantBackend == backend)
            }
        }
    }

    private func shortPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) { return "~" + path.dropFirst(home.count) }
        return path
    }
}
