import SwiftUI
import UniformTypeIdentifiers

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, newTab, passwords
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"
        case .newTab: "New Tab"
        case .passwords: "Passwords"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .newTab: "square.grid.2x2"
        case .passwords: "key"
        }
    }
}

/// Dialogs shown over the settings page (styled, in-window — no system sheets or alerts).
enum SettingsModal: Identifiable {
    case editLogin(LoginEditor.Mode)
    case confirmDelete(SavedLogin)
    case message(title: String, text: String)
    case confirm(id: String, title: String, text: String, confirm: String, perform: () -> Void)

    var id: String {
        switch self {
        case .editLogin(let m): "edit-\(m.id)"
        case .confirmDelete(let l): "delete-\(l.id)"
        case .message(let t, _): "message-\(t)"
        case .confirm(let id, _, _, _, _): "confirm-\(id)"
        }
    }
}

/// Settings, drawn inside the browser window over the page (cog button or ⌘,).
struct SettingsPage: View {
    @ObservedObject var store: TabStore
    @State private var modal: SettingsModal?

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Theme.stroke).frame(width: 1)
            VStack(spacing: 0) {
                // Sibling of the scroll view, not an overlay on it. The page
                // scroll view is an AppKit view and takes clicks drawn over it,
                // so a floating close button there never fires.
                HStack {
                    Spacer(minLength: 0)
                    ChromeButton(symbol: "xmark", help: "Close Settings (Esc)") { store.hideSettings() }
                        .accessibilityLabel("Close Settings")
                }
                .padding(.top, 14)
                .padding(.trailing, 14)
                .padding(.bottom, 2)
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        Text(store.settingsTab.title)
                            .font(.display(28))
                            .textCase(.uppercase)
                            .tracking(1.2)
                            .foregroundStyle(Theme.text)
                        switch store.settingsTab {
                        case .general: GeneralSettings(store: store, settings: store.settings, modal: $modal)
                        case .newTab: NewTabSettings(settings: store.settings)
                        case .passwords: PasswordSettings(profile: store.profile, settings: store.settings, passwords: store.passwords, modal: $modal)
                        }
                    }
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding(.horizontal, 44)
                    .padding(.top, 8)
                    .padding(.bottom, 36)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.automatic)
            }
        }
        .background(Theme.window)
        .overlay { modalLayer }
        .background {
            // Esc closes the open dialog first, then the settings page.
            // Zero size so this control cannot sit over the close button.
            Button("") { if modal != nil { modal = nil } else { store.hideSettings() } }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .animation(.easeOut(duration: 0.14), value: modal?.id)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Settings")
                .font(.display(11))
                .textCase(.uppercase)
                .tracking(1.8)
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            ForEach(SettingsTab.allCases) { tab in
                SidebarItem(tab: tab, isSelected: store.settingsTab == tab) { store.settingsTab = tab }
            }
            Spacer()
            Text(verbatim: "PARALLAX \(Self.version)")
                .font(.dataMono(10.5))
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 12)
        }
        .padding(.vertical, 28)
        .padding(.horizontal, 12)
        .frame(width: 220, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.chrome)
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    @ViewBuilder private var modalLayer: some View {
        if let modal {
            ZStack {
                Color.black.opacity(0.55)
                    .contentShape(Rectangle())
                    .onTapGesture { self.modal = nil }
                Group {
                    switch modal {
                    case .editLogin(let mode):
                        LoginEditor(mode: mode, passwords: store.passwords, windowProfile: store.profile) { self.modal = nil }
                    case .confirmDelete(let login):
                        ModalCard(title: "Delete this password?") {
                            Text("\(login.username.isEmpty ? "(no username)" : login.username) on \(login.site)")
                                .font(.ui(13)).foregroundStyle(Theme.textSecondary)
                            HStack(spacing: 8) {
                                Spacer()
                                Button("Cancel") { self.modal = nil }.buttonStyle(SettingsButtonStyle())
                                Button("Delete") { store.passwords.delete([login.id]); self.modal = nil }
                                    .buttonStyle(SettingsButtonStyle(kind: .danger))
                                    .keyboardShortcut(.defaultAction)
                            }
                        }
                    case .message(let title, let text):
                        ModalCard(title: title) {
                            Text(text).font(.ui(13)).foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Spacer()
                                Button("OK") { self.modal = nil }
                                    .buttonStyle(SettingsButtonStyle(kind: .primary))
                                    .keyboardShortcut(.defaultAction)
                            }
                        }
                    case .confirm(_, let title, let text, let confirm, let perform):
                        ModalCard(title: title) {
                            Text(text).font(.ui(13)).foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 8) {
                                Spacer()
                                Button("Cancel") { self.modal = nil }.buttonStyle(SettingsButtonStyle())
                                Button(confirm) {
                                    perform()
                                    self.modal = nil
                                }
                                .buttonStyle(SettingsButtonStyle(kind: .danger))
                            }
                        }
                    }
                }
            }
            .transition(.opacity)
        }
    }
}

private struct SidebarItem: View {
    let tab: SettingsTab
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 16)
                Text(tab.title).font(.ui(13, isSelected ? .semibold : .regular))
                Spacer(minLength: 0)
            }
            .foregroundStyle(isSelected ? Theme.text : (hovering ? Theme.text : Theme.textSecondary))
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Rectangle().fill(isSelected ? Theme.surfaceRaised : (hovering ? Theme.surfaceHover : .clear)))
            .overlay(alignment: .leading) {
                if isSelected { Rectangle().fill(Theme.glow).frame(width: 2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @Binding var modal: SettingsModal?
    @ObservedObject private var updater = SelfUpdater.shared

    var body: some View {
        SettingsCard(title: "Appearance",
                     footer: "Changes Parallax’s tabs, toolbar and new-tab page. Websites choose their own colors.") {
            SettingsRow(title: "Theme") {
                SegmentedChoice(options: AppAppearance.allCases, label: \.label, selection: $settings.appearance)
            }
        }
        SettingsCard(title: "Startup",
                     footer: "Reopens each window’s tabs and the pages you can go back to. Private windows are not saved. Takes effect on next launch.") {
            ToggleRow(title: "Reopen tabs from last time on launch", isOn: $settings.restoreTabsOnLaunch)
        }
        DefaultBrowserSettings()
        SitesSettings(store: store, sites: store.siteSettings, modal: $modal)
        SettingsCard(title: "Ads",
                     footer: "Block trackers drops common third-party ad and analytics servers on every site. The list is built into Parallax and is not downloaded. YouTube and Prime Video keep their own blockers. Open pages reload when you change a switch.") {
            ToggleRow(title: "Block trackers", isOn: $settings.blockTrackers)
            RowDivider()
            ToggleRow(title: "Block YouTube ads", isOn: $settings.blockYouTubeAds)
            RowDivider()
            ToggleRow(title: "Block Prime Video ads", isOn: $settings.blockPrimeVideoAds)
        }
        AssistantSettings(store: store, panel: store.grokPanel)
        SettingsCard(title: "About") {
            SettingsRow(title: "Version", detail: "Rebuilds Parallax from its source folder, installs it and relaunches.") {
                HStack(spacing: 12) {
                    Text(SettingsPage.version).font(.dataMono(12)).foregroundStyle(Theme.textSecondary)
                    Button(updater.isUpdating ? "Updating…" : "Update from Source") { updater.update() }
                        .buttonStyle(SettingsButtonStyle())
                        .disabled(updater.isUpdating)
                }
            }
        }
    }
}

private struct DefaultBrowserSettings: View {
    @ObservedObject private var browser = DefaultBrowser.shared

    var body: some View {
        SettingsCard(title: "Default browser",
                     footer: "macOS asks before it changes which app opens web links. Parallax has to be the running app that registered for http and https.") {
            SettingsRow(title: browser.isDefault ? "Parallax is the default" : "Use Parallax for web links",
                        detail: browser.detail) {
                Button(browser.isDefault ? "Default" : "Set as Default") { browser.makeDefault() }
                    .buttonStyle(SettingsButtonStyle(kind: .primary))
                    .disabled(browser.isDefault)
            }
        }
        .onAppear { browser.refresh() }
    }
}

private struct SitesSettings: View {
    @ObservedObject var store: TabStore
    @ObservedObject var sites: SiteSettingsStore
    @Binding var modal: SettingsModal?

    var body: some View {
        let hosts = sites.customizedHosts
        let current = SiteHost.key(for: store.selectedTab?.url ?? store.selectedTab?.displayURL)
        SettingsCard(title: "Sites",
                     footer: "Camera, microphone, location, notifications, popups, zoom, mute, and Allow HTTP are remembered per site in this profile. Work and Personal are separate. Private windows forget these when they close. Clearing site data removes cookies and cache for this profile. It does not delete saved passwords. Page notifications show while the site is open. They are not push alerts for a closed tab. Passkeys use the Mac password sheet when a site asks.") {
            if let host = current {
                let popups = sites.policy(for: host).popups
                SettingsRow(title: host, detail: "Popups on this site") {
                    Menu(popupLabel(popups)) {
                        Button("Ask") { store.setPopups(.ask, host: host) }
                        Button("Allow") { store.setPopups(.allow, host: host) }
                        Button("Block") { store.setPopups(.deny, host: host) }
                    }
                    .font(.ui(12.5))
                }
                RowDivider()
                SettingsRow(title: "Allow HTTP", detail: "Leave this site on plain HTTP. An address you type as http:// already stays on HTTP.") {
                    SquareSwitch(isOn: Binding(
                        get: { sites.policy(for: host).allowHTTP },
                        set: { sites.setAllowHTTP($0, host: host) }
                    ))
                }
                RowDivider()
                SettingsRow(title: "Site data", detail: "Cookies and cache for \(host) in this profile.") {
                    Button("Clear") { confirmClear(host: host) }
                        .buttonStyle(SettingsButtonStyle())
                }
                if !hosts.isEmpty { RowDivider() }
            }
            if hosts.isEmpty && current == nil {
                Text("Nothing remembered yet.")
                    .font(.ui(12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            } else {
                ForEach(hosts, id: \.self) { host in
                    let policy = sites.policy(for: host)
                    SettingsRow(title: host, detail: detail(policy)) {
                        Button("Reset") { sites.reset(host: host) }
                            .buttonStyle(SettingsButtonStyle())
                    }
                    if host != hosts.last { RowDivider() }
                }
            }
            RowDivider()
            SettingsRow(title: "All site data", detail: "Cookies and cache for every site in \(store.profile.label). Saved passwords stay.") {
                Button("Clear") { confirmClear(host: nil) }
                    .buttonStyle(SettingsButtonStyle())
            }
        }
    }

    private func confirmClear(host: String?) {
        if let host {
            modal = .confirm(
                id: "site-\(host)",
                title: "Clear data for \(host)?",
                text: "This removes cookies and cache for \(host) in \(store.profile.label). Saved passwords stay.",
                confirm: "Clear",
                perform: { store.clearWebsiteData(matching: host) })
        } else {
            modal = .confirm(
                id: "profile-\(store.profile.rawValue)",
                title: "Clear site data for \(store.profile.label)?",
                text: "This removes cookies and cache for every site in \(store.profile.label). Saved passwords stay.",
                confirm: "Clear",
                perform: { store.clearWebsiteData(matching: nil) })
        }
    }

    private func popupLabel(_ choice: SiteChoice) -> String {
        switch choice {
        case .ask: "Ask"
        case .allow: "Allow"
        case .deny: "Block"
        }
    }

    private func detail(_ policy: SitePolicy) -> String {
        var parts: [String] = []
        if policy.camera != .ask { parts.append("Camera \(policy.camera.rawValue)") }
        if policy.microphone != .ask { parts.append("Mic \(policy.microphone.rawValue)") }
        if policy.popups != .ask { parts.append("Popups \(policy.popups.rawValue)") }
        if policy.location != .ask { parts.append("Location \(policy.location.rawValue)") }
        if policy.notifications != .ask { parts.append("Notifications \(policy.notifications.rawValue)") }
        if abs(policy.zoom - 1) > 0.01 { parts.append("Zoom \(Int((policy.zoom * 100).rounded()))%") }
        if policy.audioMuted { parts.append("Muted") }
        if policy.allowHTTP { parts.append("HTTP allowed") }
        return parts.joined(separator: " · ")
    }
}

/// Grok Build or Claude Code for the assistant column.
private struct AssistantSettings: View {
    @ObservedObject var store: TabStore
    @ObservedObject var panel: GrokPanelSession
    /// Local copy so typing does not rebuild the editor from the published value.
    @State private var preamble: String
    @State private var audit: [AgentAudit.Entry] = []

    init(store: TabStore, panel: GrokPanelSession) {
        self.store = store
        self.panel = panel
        _preamble = State(initialValue: store.settings.assistantPreamble)
    }

    var body: some View {
        SettingsCard(title: "Assistant",
                     footer: "The column chats with Grok Build or Claude Code on this Mac. Connect is available when that program is installed. Run scripts/install.sh once if the column asks for it.") {
            backendRow(name: "Grok Build", backend: "grok", path: panel.status.grokPath)
            RowDivider()
            backendRow(name: "Claude Code", backend: "claude", path: panel.status.claudePath)
            if panel.status.hookMissing {
                Text(panel.status.detail)
                    .font(.ui(12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
        }
        SettingsCard(title: "Assistant access",
                     footer: "Reads, screenshots, and anything that changes a page ask first. Always-allow is per site. Pause stops every tool until you resume. Scripts in the page stay off.") {
            ToggleRow(title: "Pause assistant", isOn: Binding(
                get: { store.settings.assistantPaused },
                set: { store.settings.assistantPaused = $0 }
            ))
            if !store.settings.agentAllowedHosts.isEmpty {
                RowDivider()
                ForEach(store.settings.agentAllowedHosts, id: \.self) { host in
                    HStack {
                        Text(host).font(.ui(12.5)).foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Button("Remove") { store.settings.revokeAgent(host: host) }
                            .buttonStyle(SettingsButtonStyle())
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
            }
            RowDivider()
            VStack(alignment: .leading, spacing: 6) {
                ForEach(audit.suffix(8)) { entry in
                    Text("\(entry.decision) \(entry.tool) \(entry.host)")
                        .font(.dataMono(11))
                        .foregroundStyle(Theme.textTertiary)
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
        .onAppear { audit = AgentAudit.load() }
        SettingsCard(title: "First message",
                     footer: "Parallax adds this ahead of the first message in a chat. The column still shows only what you typed. A new chat picks up edits. {{tab_title}}, {{tab_url}}, and {{start_page}} fill in from the tab in the Sharing row. Clear the box to send nothing extra.") {
            VStack(alignment: .leading, spacing: 10) {
                TextEditor(text: $preamble)
                    .font(.ui(13))
                    .foregroundStyle(Theme.text)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(height: 280)
                    .clipped()
                    .background(Rectangle().fill(Theme.window))
                    .overlay(Rectangle().strokeBorder(Theme.strokeStrong))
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

    private func backendRow(name: String, backend: String, path: String) -> some View {
        SettingsRow(title: name, detail: path.isEmpty ? "Not found" : shortPath(path)) {
            HStack(spacing: 8) {
                Text(path.isEmpty ? "Not found" : "Found")
                    .font(.display(11))
                    .textCase(.uppercase)
                    .tracking(0.6)
                    .foregroundStyle(path.isEmpty ? Theme.textTertiary : Theme.success)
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

// MARK: - New Tab

private struct NewTabSettings: View {
    @ObservedObject var settings: BrowserSettings
    @State private var newTitle = ""
    @State private var newAddress = ""
    @State private var addFailed = false

    private var atLimit: Bool { settings.startShortcuts.count >= StartShortcut.maxCount }

    var body: some View {
        SettingsCard(title: "Grok", footer: "A text box on the new-tab page that drafts your question into the assistant column.") {
            ToggleRow(title: "Show “Ask Grok” prompt", isOn: $settings.showGrokPrompt)
        }

        SettingsCard(title: "Shortcuts (\(settings.startShortcuts.count) of \(StartShortcut.maxCount))") {
            if settings.startShortcuts.isEmpty {
                EmptyRow(text: "No shortcuts. Add one below.")
            }
            ForEach(Array(settings.startShortcuts.enumerated()), id: \.element.id) { index, s in
                if index > 0 { RowDivider() }
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.title).font(.ui(13.5)).foregroundStyle(Theme.text)
                        Text(s.url.absoluteString).font(.dataMono(11)).foregroundStyle(Theme.textTertiary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 12)
                    ChromeButton(symbol: "arrow.left", help: "Move left", isEnabled: index > 0, size: 26) {
                        settings.moveShortcut(id: s.id, by: -1)
                    }
                    ChromeButton(symbol: "arrow.right", help: "Move right",
                                 isEnabled: index < settings.startShortcuts.count - 1, size: 26) {
                        settings.moveShortcut(id: s.id, by: 1)
                    }
                    ChromeButton(symbol: "trash", help: "Remove \(s.title)", size: 26) { settings.removeShortcut(id: s.id) }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
        }

        SettingsCard(title: "Add a Shortcut") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    SettingsField(placeholder: "Name (optional)", text: $newTitle, onSubmit: add)
                        .frame(width: 180)
                    SettingsField(placeholder: "example.com", text: $newAddress, mono: true, onSubmit: add)
                    Button("Add", action: add)
                        .buttonStyle(SettingsButtonStyle(kind: .primary))
                        .disabled(atLimit || newAddress.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if addFailed {
                    Text("Enter a web address like example.com or https://example.com.")
                        .font(.ui(11.5)).foregroundStyle(Theme.danger)
                } else if atLimit {
                    Text("You’ve reached the limit of \(StartShortcut.maxCount) shortcuts.")
                        .font(.ui(11.5)).foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(16)
        }

        HStack {
            Spacer()
            Button("Restore Default Shortcuts") { settings.restoreDefaultShortcuts() }
                .buttonStyle(SettingsButtonStyle())
                .disabled(settings.startShortcuts == StartShortcut.defaults)
        }
        .onChange(of: newAddress) { addFailed = false }
    }

    private func add() {
        guard !atLimit else { return }
        if settings.addShortcut(title: newTitle, address: newAddress) {
            newTitle = ""; newAddress = ""; addFailed = false
        } else {
            addFailed = true
        }
    }
}

// MARK: - Passwords

private struct PasswordSettings: View {
    let profile: BrowserProfile
    @ObservedObject var settings: BrowserSettings
    @ObservedObject var passwords: PasswordStore
    @Binding var modal: SettingsModal?

    @State private var search = ""
    @State private var revealed: Set<UUID> = []
    @State private var importing = false

    private var windowLogins: [SavedLogin] {
        passwords.allLogins.filter { $0.offered(in: profile) }
    }

    private var filtered: [SavedLogin] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return windowLogins }
        return windowLogins.filter { $0.site.lowercased().contains(q) || $0.username.lowercased().contains(q) }
    }

    var body: some View {
        if let err = passwords.loadError {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                Text(err).font(.ui(12.5)).foregroundStyle(Theme.text)
                Spacer()
                Button("Try Again") { passwords.retryLoad() }.buttonStyle(SettingsButtonStyle())
            }
            .padding(14)
            .background(Rectangle().fill(Theme.surface))
            .overlay(Rectangle().strokeBorder(Theme.warning.opacity(0.6)))
        }

        SettingsCard(title: "Saving & Filling",
                     footer: "Passwords are encrypted (AES-256) on this Mac. The key stays in the login keychain on this Mac. Personal and Work do not fill each other’s logins. Private windows do not save or fill. Parallax only saves and fills on HTTPS pages (and localhost). Revealing or copying a password always asks for Touch ID or your password.") {
            ToggleRow(title: "Offer to save passwords", isOn: $settings.offerToSavePasswords)
            RowDivider()
            ToggleRow(title: "Suggest saved logins when you click a login field", isOn: $settings.suggestSavedLogins)
            RowDivider()
            ToggleRow(title: "Require Touch ID or your Mac password to fill", isOn: $settings.requireAuthToFill)
        }

        SettingsCard(title: "Saved Passwords (\(windowLogins.count))") {
            if profile.offersPasswordSave {
            HStack(spacing: 8) {
                SettingsField(placeholder: "Search sites and usernames", text: $search, icon: "magnifyingglass")
                Button { modal = .editLogin(.add) } label: { Label("Add", systemImage: "plus") }
                    .buttonStyle(SettingsButtonStyle(kind: .primary))
                Button { importing = true } label: { Label("Import", systemImage: "square.and.arrow.down") }
                    .buttonStyle(SettingsButtonStyle())
                    .help("Import a CSV exported from Apple Passwords, Chrome, Firefox, Edge or Bitwarden")
            }
            .padding(14)
            RowDivider()
            } else {
                EmptyRow(text: "Private windows don’t save or fill passwords.")
            }
            if filtered.isEmpty && profile.offersPasswordSave {
                EmptyRow(text: windowLogins.isEmpty
                         ? "No saved passwords yet. Sign in to a site and choose Save, or import a CSV."
                         : "No matches.")
            } else {
                ForEach(Array(filtered.enumerated()), id: \.element.id) { index, login in
                    if index > 0 { RowDivider() }
                    row(login)
                }
            }
        }

        if !passwords.contents.neverSave.isEmpty {
            SettingsCard(title: "Never Saved") {
                ForEach(Array(passwords.contents.neverSave.enumerated()), id: \.element) { index, site in
                    if index > 0 { RowDivider() }
                    HStack {
                        Text(site).font(.dataMono(12.5)).foregroundStyle(Theme.text)
                        Spacer()
                        Button("Remove") { passwords.removeNeverSave(site: site) }.buttonStyle(SettingsButtonStyle())
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                }
            }
        }

        Color.clear.frame(height: 0)
            .onAppear { passwords.ensureLoaded() }
            .onDisappear { revealed.removeAll() }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
                handleImport(result)
            }
    }

    private func row(_ login: SavedLogin) -> some View {
        let isRevealed = revealed.contains(login.id)
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                Text(login.site).font(.dataMono(12.5)).foregroundStyle(Theme.text).lineLimit(1)
                Text(login.username.isEmpty ? "(no username)" : login.username)
                    .font(.ui(12)).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            .frame(minWidth: 180, alignment: .leading)
            Spacer(minLength: 12)
            Text(isRevealed ? login.password : "••••••••")
                .font(.dataMono(12.5))
                .foregroundStyle(Theme.textSecondary)
                .textSelection(.enabled)
                .lineLimit(1)
                .frame(maxWidth: 180, alignment: .trailing)
                .padding(.trailing, 6)
            ChromeButton(symbol: isRevealed ? "eye.slash" : "eye", help: isRevealed ? "Hide" : "Show password", size: 26) {
                if isRevealed { revealed.remove(login.id) }
                else { OwnerAuth.authenticate(reason: "show the password for \(login.site)") { if $0 { revealed.insert(login.id) } } }
            }
            ChromeButton(symbol: "person", help: "Copy username", size: 26) {
                SensitiveClipboard.copy(login.username, clearAfter: nil)
            }
            ChromeButton(symbol: "doc.on.doc", help: "Copy password", size: 26) {
                OwnerAuth.authenticate(reason: "copy the password for \(login.site)") {
                    if $0 { SensitiveClipboard.copy(login.password, clearAfter: PasswordAssist.clipboardClearDelay) }
                }
            }
            ChromeButton(symbol: "pencil", help: "Edit", size: 26) {
                OwnerAuth.authenticate(reason: "edit the password for \(login.site)") { if $0 { modal = .editLogin(.edit(login)) } }
            }
            ChromeButton(symbol: "trash", help: "Delete", size: 26) { modal = .confirmDelete(login) }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private func handleImport(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let e):
            modal = .message(title: "Import failed", text: e.localizedDescription)
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let text = try String(contentsOf: url, encoding: .utf8)
                let tag = profile == .work ? profile.rawValue : nil
                let r = try passwords.importCSV(text, profile: tag)
                modal = .message(
                    title: "Imported passwords",
                    text: "\(r.added) added, \(r.updated) updated, \(r.unchanged) already saved, \(r.skipped) skipped (no password, or not an HTTPS site).\n\nThe CSV file isn’t encrypted. Delete it (and empty the Trash) now that it’s imported.")
            } catch {
                modal = .message(title: "Import failed", text: error.localizedDescription)
            }
        }
    }
}

// MARK: - Add / edit dialog

struct LoginEditor: View {
    enum Mode: Identifiable {
        case add, edit(SavedLogin)
        var id: String { if case .edit(let l) = self { return l.id.uuidString } else { return "add" } }
    }

    let mode: Mode
    @ObservedObject var passwords: PasswordStore
    var windowProfile: BrowserProfile = .personal
    let done: () -> Void

    @State private var site = ""
    @State private var username = ""
    @State private var password = ""
    @State private var showPassword = false

    private var existing: SavedLogin? { if case .edit(let l) = mode { return l } else { return nil } }
    private var siteKey: String? {
        if let existing { return existing.site }
        let raw = site.trimmingCharacters(in: .whitespaces)
        return LoginSite.key(for: URL(string: raw.contains("://") ? raw : "https://\(raw)"))
    }
    private var canSave: Bool { siteKey != nil && !password.isEmpty }

    var body: some View {
        ModalCard(title: existing == nil ? "Add Password" : "Edit Password") {
            VStack(alignment: .leading, spacing: 12) {
                FieldLabel("Website") {
                    if let existing {
                        Text(existing.site).font(.dataMono(12.5)).foregroundStyle(Theme.text)
                            .frame(height: 32, alignment: .leading)
                    } else {
                        SettingsField(placeholder: "example.com", text: $site, mono: true, onSubmit: save)
                        if !site.isEmpty && siteKey == nil {
                            Text("Enter an HTTPS website (or localhost).").font(.ui(11.5)).foregroundStyle(Theme.danger)
                        }
                    }
                }
                FieldLabel("Username") {
                    SettingsField(placeholder: "Username", text: $username, onSubmit: save)
                }
                FieldLabel("Password") {
                    HStack(spacing: 6) {
                        SettingsField(placeholder: "Password", text: $password, secure: !showPassword, mono: true, onSubmit: save)
                        ChromeButton(symbol: showPassword ? "eye.slash" : "eye",
                                     help: showPassword ? "Hide" : "Show", size: 32) { showPassword.toggle() }
                    }
                }
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: done).buttonStyle(SettingsButtonStyle())
                Button("Save", action: save)
                    .buttonStyle(SettingsButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
            .padding(.top, 4)
        }
        .onAppear {
            if let existing { username = existing.username; password = existing.password }
        }
    }

    private func save() {
        guard canSave else { return }
        if let existing { passwords.update(existing, username: username, password: password) }
        else if let key = siteKey, windowProfile.offersPasswordSave {
            let tag = windowProfile == .work ? windowProfile.rawValue : nil
            passwords.save(site: key, username: username, password: password, profile: tag)
        }
        done()
    }
}

// MARK: - Building blocks (Parallax style: square corners, hairline strokes, Aldrich labels)

private struct SettingsCard<Content: View>: View {
    let title: String
    var footer: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.display(11.5))
                .textCase(.uppercase)
                .tracking(1.4)
                .foregroundStyle(Theme.textTertiary)
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Rectangle().fill(Theme.surface))
                .overlay(Rectangle().strokeBorder(Theme.stroke))
            if let footer {
                Text(footer)
                    .font(.ui(11.5))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct SettingsRow<Accessory: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.ui(13.5)).foregroundStyle(Theme.text)
                if let detail {
                    Text(detail).font(.ui(11.5)).foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            accessory
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct ToggleRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        SettingsRow(title: title) { SquareSwitch(isOn: $isOn) }
            .contentShape(Rectangle())
            .onTapGesture { isOn.toggle() }
    }
}

private struct RowDivider: View {
    var body: some View { Rectangle().fill(Theme.stroke).frame(height: 1) }
}

private struct EmptyRow: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.ui(12.5))
            .foregroundStyle(Theme.textTertiary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 18)
    }
}

/// Square on/off switch: hollow when off, glowing ink when on.
private struct SquareSwitch: View {
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Rectangle()
                    .fill(isOn ? AnyShapeStyle(Theme.glowDiagonal) : AnyShapeStyle(Theme.surfaceRaised))
                    .overlay(Rectangle().strokeBorder(isOn ? Color.clear : Theme.strokeStrong))
                Rectangle()
                    .fill(isOn ? Theme.window : Theme.textSecondary)
                    .frame(width: 14, height: 14)
                    .padding(3)
            }
            .frame(width: 38, height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.14), value: isOn)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

private struct SegmentedChoice<Option: Identifiable & Hashable>: View {
    let options: [Option]
    let label: KeyPath<Option, String>
    @Binding var selection: Option

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                let selected = option == selection
                Button { selection = option } label: {
                    Text(option[keyPath: label])
                        .font(.display(11.5))
                        .textCase(.uppercase)
                        .tracking(0.8)
                        .foregroundStyle(selected ? Theme.window : Theme.textSecondary)
                        .padding(.horizontal, 14)
                        .frame(height: 28)
                        .background(Rectangle().fill(selected ? AnyShapeStyle(Theme.glowDiagonal) : AnyShapeStyle(Color.clear)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .overlay(Rectangle().strokeBorder(Theme.strokeStrong))
        .animation(.easeOut(duration: 0.12), value: selection)
    }
}

private struct SettingsField: View {
    let placeholder: String
    @Binding var text: String
    var secure = false
    var mono = false
    var icon: String? = nil
    var onSubmit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            if let icon {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textTertiary)
            }
            Group {
                if secure {
                    SecureField("", text: $text, prompt: Text(placeholder).foregroundStyle(Theme.textTertiary))
                } else {
                    TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Theme.textTertiary))
                }
            }
            .textFieldStyle(.plain)
            .font(mono ? .dataMono(12.5) : .ui(13))
            .foregroundStyle(Theme.text)
            .focused($focused)
            .onSubmit(onSubmit)
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(Rectangle().fill(Theme.window))
        .overlay(Rectangle().strokeBorder(focused ? AnyShapeStyle(Theme.glow) : AnyShapeStyle(Theme.strokeStrong),
                                          lineWidth: focused ? 1.3 : 1))
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .animation(.easeOut(duration: 0.14), value: focused)
    }
}

private struct FieldLabel<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.display(10.5)).textCase(.uppercase).tracking(1.2).foregroundStyle(Theme.textTertiary)
            content
        }
    }
}

private struct ModalCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.display(17)).textCase(.uppercase).tracking(1).foregroundStyle(Theme.text)
            content
        }
        .padding(22)
        .frame(width: 440, alignment: .leading)
        .background(Rectangle().fill(Theme.surface))
        .overlay(Rectangle().strokeBorder(Theme.strokeStrong))
        .overlay(alignment: .top) { Rectangle().fill(Theme.glow).frame(height: 1.5) }
        .shadow(color: .black.opacity(0.5), radius: 24, y: 8)
    }
}

/// Compact square button: `.primary` glows, `.danger` is red, default is a hairline outline.
struct SettingsButtonStyle: ButtonStyle {
    enum Kind { case secondary, primary, danger }
    var kind: Kind = .secondary

    func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, kind: kind)
    }

    private struct StyledButton: View {
        let configuration: Configuration
        let kind: Kind
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .labelStyle(.titleAndIcon)
                .font(.display(11.5))
                .textCase(.uppercase)
                .tracking(0.8)
                .foregroundStyle(foreground)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(Rectangle().fill(background))
                .overlay(Rectangle().strokeBorder(kind == .secondary ? Theme.strokeStrong : .clear))
                .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }

        private var foreground: Color {
            switch kind {
            case .primary: Theme.window
            case .danger: .white
            case .secondary: hovering && isEnabled ? Theme.text : Theme.textSecondary
            }
        }

        private var background: AnyShapeStyle {
            switch kind {
            case .primary: AnyShapeStyle(Theme.glowDiagonal)
            case .danger: AnyShapeStyle(Theme.danger)
            case .secondary: AnyShapeStyle(hovering && isEnabled ? Theme.surfaceRaised : Theme.surface)
            }
        }
    }
}
