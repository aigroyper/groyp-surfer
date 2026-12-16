import SwiftUI

/// Settings ▸ Privacy: clearing data (now, per site on close, at quit), Global Privacy Control, media.
struct PrivacySettings: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    @Binding var modal: SettingsModal?

    var body: some View {
        SettingsCard(title: "Clear browsing data",
                     footer: "Removes history, cookies, cache or the download list for a time range in this profile.") {
            SettingsRow(title: "Clear browsing data", detail: "⇧⌘⌫") {
                Button("Clear…") { store.showClearBrowsingData() }
                    .buttonStyle(SettingsButtonStyle())
            }
        }
        SettingsCard(title: "Forget sites",
                     footer: "When the last tab of a site closes, its cookies and website data are cleared from this profile after a few seconds, and when the app quits. A tab reopened in that time keeps them. Data a site shares with another open tab of the same site stays. Choose for one site from the Shields button.") {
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
        SettingsCard(title: "Tracking",
                     footer: "Global Privacy Control tells sites you don’t want your data sold or shared. It is honored as a legal opt-out in some places. Pages see it on their next load. Cookies, fingerprinting, scripts and trackers are in Settings ▸ Shields.") {
            ToggleRow(title: "Send Global Privacy Control", isOn: $settings.sendGlobalPrivacyControl)
            RowDivider()
            SettingsRow(title: "Always use secure connections", detail: "Addresses are upgraded to HTTPS. A site you allow on HTTP is listed under Sites.") {
                Text("On").font(theme.ui(TypeScale.footnote, .semibold)).foregroundStyle(theme.textSecondary)
            }
            RowDivider()
            SettingsRow(title: "Shields", detail: "Trackers and ads, fingerprinting, cookies and scripts.") {
                Button("Open") { store.showSettings(.shields) }
                    .buttonStyle(SettingsButtonStyle())
            }
        }
        SettingsCard(title: "Link cleaning",
                     footer: "Applies to pages you open from another site, the address bar, a bookmark or another app. A site’s links to its own pages are left as they are. Nothing is cleaned on a site you allowed ads and trackers on, so allowing a site that breaks fixes it.") {
            ToggleRow(title: "Remove tracking from addresses", isOn: $settings.stripTrackingParams,
                      detail: "Drops click ids such as fbclid, gclid and msclkid, and campaign tags (utm_), which tell a site who followed a link. The rest of the address stays as it is.")
            RowDivider()
            ToggleRow(title: "Skip tracking redirects", isOn: $settings.debounceRedirects,
                      detail: "Goes straight to the page a Google, Facebook, Instagram, Reddit, YouTube, Outlook or affiliate link leads to, so the redirect can’t log the click.")
            RowDivider()
            ToggleRow(title: "Open the original page instead of AMP", isOn: $settings.deAmp,
                      detail: "Google AMP links, and AMP pages that name their original, open on the publisher’s own site.")
        }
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
        TorSettingsCard()
    }
}
