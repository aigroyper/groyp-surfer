import SwiftUI

/// Settings ▸ Site settings: what is remembered for each site (permissions, popups, JavaScript,
/// HTTP, site data), and how pages may play media.
struct SiteSettingsPage: View {
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @Binding var modal: SettingsModal?

    var body: some View {
        SitesSettings(store: store, sites: store.siteSettings, modal: $modal)
        SettingsCard(title: "Media",
                     footer: "When autoplay is blocked, sites can still play muted video on their own, but sound waits until you click. Allow or block a single site from the site info button in the address bar.") {
            ToggleRow(title: "Block autoplay with sound", isOn: $settings.blockAutoplaySound)
            RowDivider()
            ToggleRow(title: "Automatic picture in picture", isOn: $settings.autoPictureInPicture,
                      detail: "A video playing with sound floats in its own window when you switch to another tab, minimize the window, hide the app (⌘H) or cover the window completely, and goes back into the page when you return. ⌃⌘P floats or closes it any time.")
            RowDivider()
            ToggleRow(title: "Pop out live chat with the video", isOn: $settings.popOutLiveChat,
                      detail: "When a live stream on X, YouTube, Rumble, Kick or Twitch floats, its chat opens in a small window you can move and resize. ⌃⌘C opens or closes it any time.")
        }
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
                     footer: "Camera, microphone, location, notifications, popups, zoom, mute, JavaScript, fingerprinting, forget me and Allow HTTP are remembered per site in this profile. Work and Personal are separate. Private windows forget these when they close. Clearing site data removes cookies and cache for this profile. Page notifications show while the site is open. They are not push alerts for a closed tab. Passkeys use the Mac password sheet when a site asks.") {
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
                SettingsRow(title: "JavaScript", detail: store.settings.blockScripts
                            ? "Scripts are blocked on every site (Settings ▸ Security). Turn this on to allow this site’s scripts. The page reloads."
                            : "Let this site run its scripts. Turn it off and the page reloads without them.") {
                    SquareSwitch(isOn: Binding(
                        get: { store.allowsJavaScript(onSite: host) },
                        set: { store.setJavaScript($0, host: host) }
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
                    .padding(.vertical, 12)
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
        if policy.javascript == .deny { parts.append("JavaScript off") }
        if policy.javascript == .allow { parts.append("JavaScript allowed") }
        if let level = policy.fingerprinting { parts.append("Fingerprinting \(level.label.lowercased())") }
        if let forget = policy.forget { parts.append(forget ? "Forgotten on close" : "Remembered") }
        return parts.joined(separator: " · ")
    }
}

