import SwiftUI

// MARK: - General

struct GeneralSettings: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @Binding var modal: SettingsModal?
    @ObservedObject private var updater = SelfUpdater.shared

    var body: some View {
        SettingsCard(title: "Search",
                     footer: "Text typed in the address bar that isn’t a web address is searched with this engine.") {
            SettingsRow(title: "Search engine") {
                SegmentedChoice(options: SearchEngine.allCases, label: \.label, selection: $settings.searchEngine)
            }
        }
        SettingsCard(title: "Startup",
                     footer: "Reopens each window’s tabs and the pages you can go back to. Private windows are not saved. Takes effect on next launch.") {
            ToggleRow(title: "Reopen tabs from last time on launch", isOn: $settings.restoreTabsOnLaunch)
        }
        DefaultBrowserSettings()
        NotesSettings(store: store)
        RecordingSettings(store: store)
        SitesSettings(store: store, sites: store.siteSettings, modal: $modal)
        SettingsCard(title: "Ads and trackers",
                     footer: "Blocks ads, ad pixels, analytics and session-recording servers on every site, and hides the empty boxes they leave. The filter lists come from their publishers and are checked about once a day, without cookies. Until they have downloaded, a short list built into Parallax is used. Allow a site here or from the site info button left of the address. YouTube, Prime Video and Rumble keep their own blockers. New settings apply to pages as they load.") {
            ToggleRow(title: "Block ads and trackers", isOn: $settings.blockTrackers)
            if settings.blockTrackers {
                RowDivider()
                AdBlockLevelRows(settings: settings)
                RowDivider()
                FilterListRows(settings: settings)
                RowDivider()
                SocialBlockingRows(settings: settings)
                RowDivider()
                AdExceptionsRows(store: store, settings: settings)
            }
            RowDivider()
            ToggleRow(title: "Block YouTube ads", isOn: $settings.blockYouTubeAds)
            RowDivider()
            ToggleRow(title: "Block Prime Video ads", isOn: $settings.blockPrimeVideoAds)
            RowDivider()
            ToggleRow(title: "Block Rumble ads", isOn: $settings.blockRumbleAds)
        }
        AssistantSettings(store: store, panel: store.assistant)
        GrokOverlaySettings()
        SettingsCard(title: "About") {
            SettingsRow(title: "Version", detail: "Rebuilds Parallax from its source folder, installs it and relaunches.") {
                HStack(spacing: 12) {
                    Text(SettingsPage.version).font(theme.dataMono(TypeScale.footnote)).foregroundStyle(theme.textSecondary)
                    Button(updater.isUpdating ? "Updating…" : "Update from Source") { updater.update() }
                        .buttonStyle(SettingsButtonStyle())
                        .disabled(updater.isUpdating)
                }
            }
        }
    }
}

struct DefaultBrowserSettings: View {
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

struct SitesSettings: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var sites: SiteSettingsStore
    @Binding var modal: SettingsModal?

    var body: some View {
        let hosts = sites.customizedHosts
        let current = SiteHost.key(for: store.selectedTab?.url ?? store.selectedTab?.displayURL)
        SettingsCard(title: "Sites",
                     footer: "Camera, microphone, location, notifications, popups, zoom, mute, JavaScript, and Allow HTTP are remembered per site in this profile. Work and Personal are separate. Private windows forget these when they close. Clearing site data removes cookies and cache for this profile. Page notifications show while the site is open. They are not push alerts for a closed tab. Passkeys use the Mac password sheet when a site asks.") {
            if let host = current {
                let popups = sites.policy(for: host).popups
                SettingsRow(title: host, detail: "Popups on this site") {
                    Menu(popupLabel(popups)) {
                        Button("Ask") { store.setPopups(.ask, host: host) }
                        Button("Allow") { store.setPopups(.allow, host: host) }
                        Button("Block") { store.setPopups(.deny, host: host) }
                    }
                    .font(theme.ui(TypeScale.footnote))
                }
                RowDivider()
                SettingsRow(title: "JavaScript", detail: "Let this site run its scripts. Turn it off and the page reloads without them.") {
                    SquareSwitch(isOn: Binding(
                        get: { sites.policy(for: host).allowsJavaScript },
                        set: { sites.setJavaScript($0, host: host); store.reloadSite(host) }
                    ), label: "JavaScript on \(host)")
                }
                RowDivider()
                SettingsRow(title: "Allow HTTP", detail: "Leave this site on plain HTTP. An address you type as http:// already stays on HTTP.") {
                    SquareSwitch(isOn: Binding(
                        get: { sites.policy(for: host).allowHTTP },
                        set: { sites.setAllowHTTP($0, host: host) }
                    ), label: "Allow HTTP on \(host)")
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
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textSecondary)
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
        if !policy.allowsJavaScript { parts.append("JavaScript off") }
        return parts.joined(separator: " · ")
    }
}

/// Sites where ads and trackers are allowed, with Remove, and a field to add one.
private struct AdExceptionsRows: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Allowed sites")
                .font(theme.ui(TypeScale.footnote, .semibold))
                .foregroundStyle(theme.textSecondary)
            if settings.adBlockExceptions.isEmpty {
                Text("None. Ads and trackers are blocked everywhere.")
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textTertiary)
            }
            ForEach(settings.adBlockExceptions, id: \.self) { site in
                HStack {
                    Icon(.shieldOff, size: 13).foregroundStyle(theme.textTertiary)
                    Text(site).font(theme.dataMono(TypeScale.footnote)).foregroundStyle(theme.textSecondary)
                    Spacer()
                    Button("Remove") {
                        settings.blockAds(on: site)
                        store.reloadAfterAdRulesChange(site: site)
                    }
                    .buttonStyle(SettingsButtonStyle())
                }
            }
            HStack(spacing: 8) {
                TextField("example.com", text: $draft)
                    .textFieldStyle(.plain)
                    .font(theme.ui(TypeScale.footnote))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(theme.controlShape.fill(theme.window))
                    .overlay(theme.controlShape.strokeBorder(theme.strokeStrong))
                    .onSubmit(add)
                Button("Allow", action: add)
                    .buttonStyle(SettingsButtonStyle())
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
    }

    private func add() {
        guard let key = settings.allowAds(on: draft) else { return }
        draft = ""
        store.reloadAfterAdRulesChange(site: key)
    }
}
