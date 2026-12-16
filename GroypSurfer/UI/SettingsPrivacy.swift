import SwiftUI

/// Settings ▸ Privacy: what is blocked on every site (trackers, ads, fingerprinting, cookies,
/// tracking links), then clearing data (now, per site on close, at quit), Global Privacy Control,
/// secure DNS, and the privacy button.
struct PrivacySettings: View {
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @ObservedObject var sites: SiteSettingsStore

    var body: some View {
        BlockingSettings(store: store, settings: settings, sites: sites)
        SettingsCard(title: "Clear browsing data",
                     footer: "Removes history, cookies, cache or the download list for a time range in this profile.") {
            SettingsRow(title: "Clear browsing data", detail: "⇧⌘⌫") {
                Button("Clear…") { store.showClearBrowsingData() }
                    .buttonStyle(SettingsButtonStyle())
            }
        }
        SettingsCard(title: "Forget sites",
                     footer: "When the last tab of a site closes, its cookies and website data are cleared from this profile after a few seconds, and when the app quits. A tab reopened in that time keeps them. Data a site shares with another open tab of the same site stays. Choose for one site from the privacy button.") {
            ToggleRow(title: "Forget me when I close a site", isOn: $settings.forgetSitesOnClose,
                      detail: "You are signed out of sites the next time you open them.")
        }
        SettingsCard(title: "Clear when quitting",
                     footer: "Erased from this profile each time the app quits. Private windows keep nothing anyway.") {
            ForEach(ClearOnQuit.allCases) { kind in
                ToggleRow(title: kind.label, isOn: Binding(
                    get: { settings.clearOnQuit.contains(kind) },
                    set: { on in if on { settings.clearOnQuit.insert(kind) } else { settings.clearOnQuit.remove(kind) } }
                ), detail: kind.detail)
                if kind != ClearOnQuit.allCases.last { RowDivider() }
            }
        }
        SettingsCard(title: "Global Privacy Control",
                     footer: "Global Privacy Control tells sites you don’t want your data sold or shared. It is honored as a legal opt-out in some places. Pages see it on their next load.") {
            ToggleRow(title: "Send Global Privacy Control", isOn: $settings.sendGlobalPrivacyControl)
        }
        SettingsCard(title: "Secure DNS",
                     footer: "WebKit looks up addresses through macOS, so Groyp Surfer can’t pick its own DNS server the way Chrome does. To encrypt lookups for every app, install an encrypted DNS profile from your DNS provider (Cloudflare, NextDNS, Quad9) or turn on iCloud Private Relay.") {
            SettingsRow(title: "Uses the Mac’s DNS settings") {
                Button("Open Network Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(SettingsButtonStyle())
            }
        }
        PrivacyButtonSettings(settings: settings)
    }
}
