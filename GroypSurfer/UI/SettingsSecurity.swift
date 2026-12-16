import SwiftUI

/// Settings ▸ Advanced security measures: the dangerous-site check (on by default), then opt-in
/// switches that make some sites stop working in exchange for less exposure. Per profile.
struct SecuritySettings: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @ObservedObject private var downloads: DownloadManager

    init(store: TabStore, settings: BrowserSettings) {
        self.store = store
        self.settings = settings
        self._downloads = ObservedObject(wrappedValue: store.downloads)
    }

    var body: some View {
        SettingsCard(title: "Dangerous sites",
                     footer: "Groyp Surfer checks each page you open against two public lists from malware-filter: Phishing Domains (from OpenPhish, IPThreat and PhishTank) and Online Malicious Domains (from abuse.ch’s URLhaus). The lists are downloaded without cookies about every 12 hours and kept on this Mac, so the check works offline and the pages you open aren’t sent anywhere. WebKit’s own fraudulent website warning stays on as well.") {
            ToggleRow(title: "Block dangerous sites", isOn: $settings.blockDangerousSites,
                      detail: "A page on a phishing or malware list shows a warning instead of loading. Visit Anyway lets that site through until you quit Groyp Surfer.")
        }

        Text("The protections below are stricter. Each one can stop parts of some sites from working, so they are all off until you turn them on. When one blocks something, a short message says so.")
            .font(theme.ui(TypeScale.footnote))
            .foregroundStyle(theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)

        SettingsCard(title: "Downloads",
                     footer: blockedFooter) {
            ToggleRow(title: "Block all downloads", isOn: $settings.security.blockDownloads,
                      detail: "No file is saved from the web: links, files started by hidden frames or scripts, Save Link As, Save Image As and Save Page As. Printing to PDF still works.")
        }

        SettingsCard(title: "Pages") {
            ToggleRow(title: "Block pop-ups without a click", isOn: $settings.security.blockPopups,
                      detail: "A page opens a new tab or window only when you click, even on sites you allowed pop-ups for.")
            RowDivider()
            ToggleRow(title: "Block frames from other sites", isOn: $settings.security.blockThirdPartyFrames,
                      detail: "Embedded content from another site doesn’t load: ads, videos, maps, comment boxes, sign-in and payment widgets.")
            RowDivider()
            ToggleRow(title: "Lockdown Mode for web pages", isOn: $settings.security.lockdownMode,
                      detail: "Apple’s Lockdown Mode protections: no JavaScript JIT or WebAssembly, and fewer fonts and media formats. Pages are slower. Applies on the next load.")
        }

        SettingsCard(title: "Cookie banners",
                     footer: "Works on the common consent platforms (OneTrust, Cookiebot, Didomi, Quantcast, TrustArc, Usercentrics, Sourcepoint and others) and on banners that say “Reject all” or “Only necessary” in most European languages. The rules are built in; nothing is downloaded.") {
            ToggleRow(title: "Reject cookie banners automatically", isOn: $settings.security.rejectCookieBanners,
                      detail: "Presses “Reject all” or “Only necessary” for you. A banner with no way to say no is hidden instead, without accepting. To answer a site’s banner yourself, turn this off and reload. Applies on the next load.")
        }

        SettingsCard(title: "Connections") {
            ToggleRow(title: "HTTPS only, no exceptions", isOn: $settings.security.httpsOnly,
                      detail: "Plain HTTP pages don’t load, even when typed or allowed for a site. Local addresses (localhost, 192.168.x.x, .local) still can.")
            RowDivider()
            ToggleRow(title: "Turn off JavaScript on HTTP pages", isOn: $settings.security.noJavaScriptOnHTTP,
                      detail: "Pages that load over plain HTTP run without scripts. Local addresses are not affected.")
        }

        SettingsCard(title: "Device and app access",
                     footer: "Camera, microphone and location choices you made for single sites are kept, and apply again when this is off.") {
            ToggleRow(title: "Block camera, microphone and location", isOn: $settings.security.blockDeviceAccess,
                      detail: "Sites are refused without being asked, including sites you allowed before.")
            RowDivider()
            ToggleRow(title: "Block links that open other apps", isOn: $settings.security.blockExternalApps,
                      detail: "Links such as zoommtg:, mailto: or steam: from a page do nothing instead of asking to open an app.")
            RowDivider()
            ToggleRow(title: "Block pages from reading the clipboard", isOn: $settings.security.blockClipboardRead,
                      detail: "Scripts can’t read what you copied. Pasting with ⌘V still works. Applies on the next load.")
        }

        if settings.security.enabledCount > 0 {
            SettingsCard(title: "Reset") {
                SettingsRow(title: "\(settings.security.enabledCount) of \(SecurityMeasures.count) measures on") {
                    Button("Turn All Off") { settings.security = SecurityMeasures() }
                        .buttonStyle(SettingsButtonStyle())
                }
            }
        }
    }

    private var blockedFooter: String? {
        guard settings.security.blockDownloads, downloads.blockedCount > 0 else { return nil }
        let n = downloads.blockedCount
        return "\(n) download\(n == 1 ? "" : "s") blocked since Groyp Surfer opened."
    }
}

/// Shown at the top of the downloads popup and page while downloads are blocked.
struct DownloadsBlockedBanner: View {
    @Environment(\.theme) private var theme
    let openSettings: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Icon(.ban, size: 16).foregroundStyle(theme.danger).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text("Downloads are blocked")
                    .font(theme.ui(TypeScale.footnote, .semibold)).foregroundStyle(theme.text)
                Text("Turned off in Advanced security measures. Nothing will be saved from the web until you turn it back on.")
                    .font(theme.ui(11)).foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Settings", action: openSettings)
                    .buttonStyle(.plain)
                    .font(theme.ui(11, .medium))
                    .foregroundStyle(theme.accentInkMuted)
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(theme.surfaceRaised)
        .accessibilityElement(children: .combine)
    }
}
